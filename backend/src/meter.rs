// SPDX-License-Identifier: MPL-2.0
use crate::model::Service;
use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "UPPERCASE")]
pub enum Currency {
    Usd,
    Cny,
}

#[derive(Deserialize)]
pub struct Sample {
    pub input: u64,
    pub output: u64,
    pub cache: u64,
    pub tokens: u64,
    pub cost: Option<f64>,
    pub currency: Currency,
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
    // Missing on historical Pi estimates. Never merge those into current rates.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub currency: Option<Currency>,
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
    let row = if let Some(t) = totals.iter_mut().find(|t| {
        t.model == service.model && t.provider == provider && t.currency == Some(sample.currency)
    }) {
        t
    } else {
        totals.push(Total {
            provider: provider.into(),
            currency: Some(sample.currency),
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keeps_old_estimates_and_currencies_separate() {
        let mut totals: Vec<Total> = serde_json::from_str(
            r#"[{"provider":"moonshotai-cn","model":"kimi-k3","input":1,"cache":0,"output":0,"tokens":1,"requests":1,"unpriced":0,"cost":0.1}]"#,
        ).unwrap();
        let service: Service = serde_json::from_str(
            r#"{"catalog":{"provider":"moonshotai-cn","oauth":false,"levels":[]},"model":"kimi-k3","endpoint":"https://api.moonshot.cn/v1"}"#,
        ).unwrap();
        for currency in [Currency::Cny, Currency::Usd, Currency::Cny] {
            record(
                &mut totals,
                &service,
                Sample {
                    input: 1,
                    output: 0,
                    cache: 0,
                    tokens: 1,
                    cost: Some(0.2),
                    currency,
                },
            );
        }
        let rows = serde_json::to_value(totals).unwrap();
        assert_eq!(rows.as_array().unwrap().len(), 3);
        assert!(rows[0].get("currency").is_none());
        assert_eq!(rows[1]["currency"], "CNY");
        assert_eq!(rows[1]["cost"], 0.4);
        assert_eq!(rows[2]["currency"], "USD");
        assert_eq!(rows[2]["cost"], 0.2);
    }
}
