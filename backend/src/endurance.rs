// SPDX-License-Identifier: MPL-2.0
use super::*;
use std::time::Instant;

// Opt in to a longer wall-clock soak with MOWEN_SOAK_SECONDS. No credentials or network.
#[test]
fn sustained_streams_and_recovery() {
    let (dir, mut app) = setup();
    let seconds = std::env::var("MOWEN_SOAK_SECONDS")
        .ok()
        .and_then(|s| s.parse::<u64>().ok())
        .unwrap_or(0);
    let size = if seconds == 0 { 80 } else { 1500 };
    let service = app.library.chats[0].service.clone();
    for i in 1..size {
        let mut c = Chat::new(service.clone());
        c.name = format!("sample {i}");
        app.library.chats.push(c);
    }
    let mut streams = vec![];
    for i in 0..6 {
        let id = app.library.chats[i].id;
        app.library.selected = id;
        streams.push((id, inject(&mut app, "sample")));
    }
    let begin = Instant::now();
    storage::save(&app.file, &mut app.library, None, &[]).unwrap();
    let save = begin.elapsed();
    let mut times = Vec::new();
    let start = Instant::now();
    let mut bytes = 0;
    loop {
        for (_, tx) in &streams {
            tx.try_send(Event::Delta("示例".into())).unwrap();
        }
        let tick = Instant::now();
        let event = app.poll().unwrap();
        assert_eq!(event["updates"].as_array().unwrap().len(), streams.len());
        assert!(event.get("library").is_none());
        bytes += serde_json::to_vec(&event).unwrap().len();
        times.push(tick.elapsed().as_micros());
        if times.len() >= 500 && start.elapsed().as_secs() >= seconds {
            break;
        }
        if times.len() >= 500 {
            std::thread::sleep(std::time::Duration::from_millis(33));
        }
    }
    times.sort_unstable();
    let tick = Instant::now();
    for (_, tx) in &streams {
        tx.try_send(Event::End(Ok(()))).unwrap();
    }
    app.poll().unwrap();
    let finish = tick.elapsed();
    assert!(app.runs.is_empty());
    drop(app);
    let tick = Instant::now();
    let mut reopened = Backend::open(dir.path().into(), setup().1.library).unwrap();
    let reopen = tick.elapsed();
    assert_eq!(reopened.library.chats.len(), size);
    for (id, _) in &streams {
        let reply = reopened.library.chat(*id).unwrap().messages.last().unwrap();
        assert!(!reply.interrupted);
        assert_eq!(reply.text, "示例".repeat(times.len()));
    }
    eprintln!("chats={size} streams={} ticks={} p50_us={} p95_us={} bytes/tick={} save={save:?} finish={finish:?} reopen={reopen:?}",streams.len(),times.len(),times[times.len()/2],times[times.len()*95/100],bytes/times.len());
}

#[test]
fn meter_stays_with_original_service_and_survives_restart() {
    let (dir, mut app) = setup();
    let id = app.library.selected;
    for (name, cost) in [
        ("first", Some(0.12)),
        ("second", None),
        ("first", Some(0.0)),
    ] {
        let chat = app.library.chat(id).unwrap();
        chat.service.model = name.into();
        let tx = inject(&mut app, "question");
        tx.try_send(Event::Meter(meter::Sample {
            input: 1,
            output: 2,
            cache: 3,
            tokens: 6,
            currency: meter::Currency::Usd,
            cost,
        }))
        .unwrap();
        assert!(app.poll().unwrap()["meters"][id.to_string()].is_array());
        assert!(app.poll().unwrap().get("meters").is_none());
        tx.try_send(Event::Delta("reply".into())).unwrap();
        tx.try_send(Event::End(Ok(()))).unwrap();
        app.poll().unwrap();
    }
    drop(app);
    let mut app = Backend::open(dir.path().into(), setup().1.library).unwrap();
    let chat = app.library.chat(id).unwrap();
    assert_eq!(chat.meter.len(), 2);
    let first = &chat.meter[0];
    assert_eq!(first.provider, "127.0.0.1:1");
    assert!(first.currency == Some(meter::Currency::Usd));
    assert_eq!(
        (first.requests, first.unpriced, first.tokens, first.cost),
        (2, 1, 12, 0.12)
    );
    assert_eq!(chat.meter[1].unpriced, 1);
    let message = chat.messages.last().unwrap().id;
    app.execute(Command::Fork { id: message }).unwrap();
    assert!(app
        .library
        .chat(app.library.selected)
        .unwrap()
        .meter
        .is_empty());
}

#[test]
fn repeated_stop_and_restart_isolates_receivers() {
    let (dir, mut app) = setup();
    let id = app.library.selected;
    for i in 0..50 {
        let tx = inject(&mut app, "question");
        tx.try_send(Event::Delta(i.to_string())).unwrap();
        app.poll().unwrap();
        app.execute(Command::Stop { id }).unwrap();
        assert!(tx.try_send(Event::Delta("late".into())).is_err());
        assert!(app.runs.is_empty());
        if i % 10 == 9 {
            drop(app);
            app = Backend::open(dir.path().into(), setup().1.library).unwrap();
            let reply = app.library.chat(id).unwrap().messages.last().unwrap();
            assert!(reply.interrupted);
            assert_eq!(reply.text, i.to_string());
        }
    }
}
