// SPDX-License-Identifier: MPL-2.0
use crate::model::Service;
use serde::{Deserialize, Serialize};

#[derive(Deserialize)]
pub struct Sample {
    pub input: u64,
    pub output: u64,
    pub cache: u64,
    pub tokens: u64,
    pub cost: Option<f64>,
}

#[derive(Clone, Serialize, Deserialize, Default)]
pub struct Total {
    pub provider: String,
    pub model: String,
    pub tokens: u64,
    pub input: u64,
    pub output: u64,
    pub cache: u64,
    pub requests: u64,
    pub unpriced: u64,
    pub cost: f64,
}

pub fn record(totals: &mut Vec<Total>, service: &Service, sample: Sample) {
    // Never retain the URL path, query, credentials or message body in reporting.
    let provider = service
        .catalog
        .as_ref()
        .map(|c| c.provider.as_str())
        .or_else(|| {
            service
                .endpoint
                .strip_prefix("https://")?
                .split(['/', '?', '#'])
                .next()?
                .rsplit('@')
                .next()
        })
        .unwrap_or("custom");
    let row = if let Some(t) = totals
        .iter_mut()
        .find(|t| t.model == service.model && t.provider == provider)
    {
        t
    } else {
        totals.push(Total {
            provider: provider.into(),
            model: service.model.clone(),
            ..Total::default()
        });
        totals.last_mut().unwrap()
    };
    row.requests = row.requests.saturating_add(1);
    row.input = row.input.saturating_add(sample.input);
    row.output = row.output.saturating_add(sample.output);
    row.cache = row.cache.saturating_add(sample.cache);
    row.tokens = row.tokens.saturating_add(sample.tokens);
    if let Some(price) = sample
        .cost
        .filter(|v| *v > 0.0 && (row.cost + v).is_finite())
    {
        row.cost += price;
    } else {
        row.unpriced = row.unpriced.saturating_add(1);
    }
}
