// SPDX-License-Identifier: MPL-2.0
use super::*;

impl Backend {
    // Each run owns its receiver. Stop/delete drops it, so delayed chunks cannot reach a retry.
    pub(super) fn poll(&mut self) -> Result<Value> {
        let mut updates = vec![];
        let mut finished = vec![];
        let mut usage = HashMap::new();
        let mut meters = HashMap::new();
        self.changed = Some(self.runs.keys().copied().collect());
        let mut snapshot = false;
        for (&id, run) in &mut self.runs {
            let chat = self.library.chat(id)?;
            let message = chat.messages.last_mut().ok_or("找不到回复。")?;
            let mut delta = String::new();
            let mut supplement = None;
            let mut done = false;
            for _ in 0..128 {
                let result = match run.rx.try_recv() {
                    Ok(Event::Delta(text)) => {
                        if !run.compact {
                            delta.push_str(&text);
                        }
                        continue;
                    }
                    Ok(Event::Request(request, send)) => {
                        run.pending = Some((request, send));
                        break;
                    }
                    Ok(Event::Dismiss(request)) => {
                        if run.pending.as_ref().is_some_and(|(a, _)| a.id == request) {
                            run.pending = None;
                        }
                        continue;
                    }
                    Ok(Event::Meter(sample)) => {
                        meter::record(&mut chat.meter, &chat.service, sample);
                        meters.insert(id, chat.meter.clone());
                        continue;
                    }
                    Ok(Event::Stats(stats)) => {
                        usage.insert(id, stats.clone());
                        chat.usage = Some(stats);
                        continue;
                    }
                    Ok(Event::Step(mut step)) => {
                        if !run.compact && message.steps.len() < 512 {
                            // The current poll can contain multiple interleaved deltas and steps.
                            step.text_offset = Some(message.text.len() + delta.len());
                            message.steps.push(step);
                            snapshot = true;
                        }
                        continue;
                    }
                    Ok(Event::Steered(item)) => {
                        if let Some(flow) = &mut run.flow {
                            if flow.steering == Some(item) {
                                if let Some(i) = chat.queued.iter().position(|q| q.id == item) {
                                    supplement = Some(chat.queued.remove(i).text);
                                    snapshot = true;
                                }
                                flow.steering = None;
                            }
                        }
                        continue;
                    }
                    Ok(Event::Tool(activity)) => {
                        run.tool = activity;
                        continue;
                    }
                    Ok(Event::End(r)) => r,
                    Err(TryRecvError::Empty) => break,
                    Err(TryRecvError::Disconnected) => Err("连接意外中断。"),
                };
                if let Err(error) = result {
                    self.failures.insert(id, error);
                } else if run.compact {
                    // Compaction completed without adding a chat message.
                } else if message.text.trim().is_empty() && delta.trim().is_empty() {
                    self.failures
                        .insert(id, "模型未返回文字，请重试或更换模型。");
                } else {
                    message.interrupted = false;
                }
                done = true;
                finished.push(id);
                break;
            }
            if done || !delta.is_empty() {
                message.text.push_str(&delta);
                updates.push(json!({"chat":id,"reply":message.id,"text":delta,"interrupted":message.interrupted}));
            }
            if let Some(text) = supplement {
                let i = chat.messages.len() - 2;
                let prefix = if self.reply_in_english {
                    "Additional instructions: "
                } else {
                    "补充要求："
                };
                chat.messages[i]
                    .text
                    .push_str(&format!("\n\n{prefix}{text}"));
            }
        }
        let (group_save, group_updates) = self.poll_groups()?;
        snapshot |= group_save;
        snapshot |= self.poll_teams()?;
        snapshot |= self.poll_dynamic()?;
        let save = !finished.is_empty() || snapshot;
        for id in finished {
            let flow = self
                .runs
                .remove(&id)
                .and_then(|mut r| r.flow.take().filter(|f| f.drain));
            if let Some(flow) = flow {
                if !self.failures.contains_key(&id) && !self.library.chat(id)?.queued.is_empty() {
                    if let Err(err) = self.resume(id, flow.key, flow.documents) {
                        self.failures.insert(id, err);
                    }
                    snapshot = true;
                }
            }
        }
        if save {
            let mut idle: Vec<_> = self
                .slots
                .iter()
                .filter(|(id, _)| !self.runs.contains_key(id))
                .filter_map(|(id, s)| Some((s.idle()?, *id)))
                .collect();
            idle.sort_unstable();
            for (_, id) in idle.into_iter().rev().skip(3) {
                self.slots.remove(&id);
            }
            self.save(&[]);
        }
        let mut result = self.response(snapshot, if snapshot { vec![] } else { updates });
        // Snapshots already carry the totals. Idle ticks need no library scan.
        if !snapshot {
            if !group_updates.is_empty() {
                result["groupUpdates"] = Value::Array(group_updates);
            }
            if !usage.is_empty() {
                result["usage"] = json!(usage);
            }
            if !meters.is_empty() {
                result["meters"] = json!(meters);
            }
        }
        Ok(result)
    }

    pub(super) fn response(&self, snapshot: bool, updates: Vec<Value>) -> Value {
        let mut value = json!({"active":self.runs.keys().copied().chain(self.dynamic.keys().copied()).chain(self.teams.keys().copied()).chain(self.group_jobs.iter().map(|j|j.chat)).collect::<HashSet<_>>(),"updates":updates,
            "failures":self.failures,"storageError":self.storage_error});
        value["steering"] = json!(self
            .runs
            .values()
            .filter_map(|r| r.flow.as_ref()?.steering)
            .collect::<Vec<_>>());
        value["approvals"] = json!(self
            .runs
            .iter()
            .filter_map(|(id, r)| r.pending.as_ref().map(|(a, _)| (id, a)))
            .collect::<HashMap<_, _>>());
        for job in &self.group_jobs {
            if let Some((request, _)) = job.run.as_ref().and_then(|r| r.pending.as_ref()) {
                let mut entry = json!(request);
                entry["detail"] = json!(format!("{}\n{}", job.label, request.detail));
                value["approvals"]
                    .as_object_mut()
                    .unwrap()
                    .entry(job.chat.to_string())
                    .or_insert(entry);
            }
        }
        value["tools"] = json!(self
            .runs
            .iter()
            .filter(|(_, r)| !r.tool.name.is_empty())
            .map(|(id, r)| (id, &r.tool))
            .collect::<HashMap<_, _>>());
        if snapshot {
            value["fastAvailable"] = json!(self
                .library
                .chats
                .iter()
                .find(|chat| chat.id == self.library.selected)
                .is_some_and(|chat| chat.service.supports_fast()));
            if let Some(ids) = &self.changed {
                value["order"] = json!(self.library.chats.iter().map(|c| c.id).collect::<Vec<_>>());
                value["library"] = json!({"selected":self.library.selected,"projects":self.library.projects,
                  "bots":self.library.bots,"services":self.library.services,"chats":self.library.chats.iter().filter(|c|ids.contains(&c.id)).collect::<Vec<_>>()});
            } else {
                value["library"] = json!(self.library);
            }
            value["fullAccess"] = json!(self.full_access);
        }
        value
    }
}
