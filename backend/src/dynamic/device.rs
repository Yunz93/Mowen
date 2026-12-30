// SPDX-License-Identifier: MPL-2.0
use super::*;
#[derive(Clone, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Step {
    op: String,
    #[serde(default)]
    target: String,
    #[serde(default)]
    value: String,
}
pub(super) fn valid(steps: &[Step]) -> bool {
    steps.len() <= 32
        && steps.last().is_some_and(|x| x.op == "expect")
        && steps.iter().any(|x| x.op == "restart")
        && steps.iter().all(|x| {
            !x.target
                .chars()
                .chain(x.value.chars())
                .any(char::is_control)
                && match x.op.as_str() {
                    "restart" => x.target.is_empty() && x.value.is_empty(),
                    "tap" => valid_text(&x.target, 100) && x.value.is_empty(),
                    "type" | "expect" => valid_text(&x.target, 100) && valid_text(&x.value, 200),
                    _ => false,
                }
        })
}

use base64::Engine;
use std::{fs, path::Path, process::Stdio};
use tokio::process::Command;
use workspace::ENV;
fn prepare(root: &Path, files: &BTreeMap<String, String>, steps: &[Step]) -> Result<()> {
    if files.is_empty() || files.len() > 12 || !valid(steps) {
        return Err(ENV);
    }
    let scheme = root.join("AppHarness.xcodeproj/xcshareddata/xcschemes");
    for dir in [root.join("App"), root.join("UITests"), scheme.clone()] {
        fs::create_dir_all(dir).map_err(|_| ENV)?;
    }
    let payload = base64::engine::general_purpose::STANDARD
        .encode(serde_json::to_vec(steps).map_err(|_| ENV)?);
    let test = include_str!("ios/Scenario.swift").replace("__ACTIONS__", &payload);
    fs::write(root.join("UITests/Scenario.swift"), test).map_err(|_| ENV)?;
    fs::write(
        root.join("AppHarness.xcodeproj/project.pbxproj"),
        include_str!("ios/Template.pbxproj"),
    )
    .map_err(|_| ENV)?;
    fs::write(
        scheme.join("AppHarness.xcscheme"),
        include_str!("ios/Template.xcscheme"),
    )
    .map_err(|_| ENV)?;
    for i in 0..12 {
        fs::write(
            root.join(format!("App/File{i}.swift")),
            files.values().nth(i).map_or("", String::as_str),
        )
        .map_err(|_| ENV)?;
    }
    Ok(())
}
// Simulator services launch the app outside sandbox-exec. Restrict this
// adapter to dedicated VirtualMac guests without non-loopback interfaces.
pub(super) fn offline_guest() -> bool {
    let Ok(hw) = std::process::Command::new("/usr/sbin/sysctl")
        .args(["-n", "hw.model"])
        .env_clear()
        .output()
    else {
        return false;
    };
    if !hw.status.success() || !hw.stdout.starts_with(b"VirtualMac") {
        return false;
    }
    let Ok(net) = std::process::Command::new("/sbin/ifconfig")
        .arg("-l")
        .env_clear()
        .output()
    else {
        return false;
    };
    net.status.success()
        && String::from_utf8_lossy(&net.stdout)
            .split_whitespace()
            .all(|x| matches!(x, "lo0" | "gif0" | "stf0" | "anpi0"))
        && net.stdout.starts_with(b"lo0")
}
struct Device(String);
impl Drop for Device {
    fn drop(&mut self) {
        // Only a UUID returned by this invocation's successful create.
        let _ = std::process::Command::new("/usr/bin/xcrun")
            .args(["simctl", "delete", &self.0])
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .map(|mut p| {
                std::thread::spawn(move || {
                    let _ = p.wait();
                })
            });
    }
}
fn xcrun() -> Command {
    let mut cmd = Command::new("/usr/bin/xcrun");
    cmd.env_clear()
        .env("PATH", "/usr/bin:/bin:/usr/sbin:/sbin")
        .env("LANG", "en_US.UTF-8")
        .env("HOME", std::env::var_os("HOME").unwrap_or_default())
        .kill_on_drop(true)
        .stdin(Stdio::null());
    cmd
}
pub(super) async fn run(
    files: &BTreeMap<String, String>,
    steps: &[Step],
) -> Result<(i32, String, bool)> {
    if !offline_guest() || !valid(steps) {
        return Err(ENV);
    }
    run_checked(files, steps, offline_guest).await
}
async fn run_checked(
    files: &BTreeMap<String, String>,
    steps: &[Step],
    isolated: fn() -> bool,
) -> Result<(i32, String, bool)> {
    let temp = tempfile::tempdir().map_err(|_| ENV)?;
    let dir = temp.path();
    prepare(dir, files, steps)?;
    let inventory = xcrun()
        .args(["simctl", "list", "runtimes", "--json"])
        .output()
        .await
        .map_err(|_| ENV)?;
    let runtimes: Value = serde_json::from_slice(&inventory.stdout).map_err(|_| ENV)?;
    let runtime = runtimes["runtimes"]
        .as_array()
        .ok_or(ENV)?
        .iter()
        .filter(|r| r["isAvailable"] == true)
        .filter_map(|r| r["identifier"].as_str())
        .filter_map(|id| {
            let version = id
                .strip_prefix("com.apple.CoreSimulator.SimRuntime.iOS-")?
                .split('-')
                .map(str::parse::<u32>)
                .collect::<std::result::Result<Vec<_>, _>>()
                .ok()?;
            Some((version, id))
        })
        .max()
        .ok_or(ENV)?
        .1;
    let created = xcrun()
        .args([
            "simctl",
            "create",
            &format!("Mowen-{}", Uuid::new_v4()),
            "com.apple.CoreSimulator.SimDeviceType.iPhone-16",
            runtime,
        ])
        .output()
        .await
        .map_err(|_| ENV)?;
    if !created.status.success() {
        return Err(ENV);
    }
    let sim = Device(
        Uuid::parse_str(String::from_utf8_lossy(&created.stdout).trim())
            .map_err(|_| ENV)?
            .to_string()
            .to_ascii_uppercase(),
    );
    if !isolated() {
        return Err(ENV);
    }
    let boot = xcrun()
        .args(["simctl", "bootstatus", &sim.0, "-b"])
        .output()
        .await
        .map_err(|_| ENV)?;
    if !boot.status.success() || !isolated() {
        return Err(ENV);
    }
    let log = dir.join("test.log");
    let file = fs::File::create(&log).map_err(|_| ENV)?;
    let code = xcrun()
        .current_dir(dir)
        .args([
            "xcodebuild",
            "-quiet",
            "-configuration",
            "Debug",
            "-resultBundlePath",
            "Report.xcresult",
            "-project",
            "AppHarness.xcodeproj",
            "-scheme",
            "AppHarness",
            "-sdk",
            "iphonesimulator",
            "-derivedDataPath",
            "Build",
            "-disableAutomaticPackageResolution",
            "-parallel-testing-enabled",
            "NO",
            "-destination",
            &format!("platform=iOS Simulator,id={}", sim.0),
            "test",
        ])
        .stdout(file.try_clone().map_err(|_| ENV)?)
        .stderr(file)
        .status()
        .await
        .map_err(|_| ENV)?;
    if !isolated() || log.metadata().map_err(|_| ENV)?.len() > 2_000_000 {
        return Err(ENV);
    }
    let text = fs::read_to_string(log)
        .map_err(|_| ENV)?
        .replace(&dir.display().to_string(), "<临时工程>");
    let report = xcrun()
        .current_dir(dir)
        .args([
            "xcresulttool",
            "get",
            "test-results",
            "summary",
            "--path",
            "Report.xcresult",
        ])
        .output()
        .await
        .map_err(|_| ENV)?;
    #[cfg(test)]
    if !code.success() {
        eprintln!(
            "{} {}",
            text.chars().take(800).collect::<String>(),
            String::from_utf8_lossy(&report.stdout)
                .chars()
                .take(1000)
                .collect::<String>()
        );
    }
    if !report.status.success() {
        return Err(ENV);
    }
    let summary: Value = serde_json::from_slice(&report.stdout).map_err(|_| ENV)?;
    if summary["totalTestCount"] != 1 || summary["skippedTests"] != 0 {
        return Err(ENV);
    }
    if summary["failedTests"] == 1 {
        if let Some(line) = text
            .lines()
            .find(|s| s.contains("Scenario.swift:") && s.contains("XCTAssert"))
        {
            return Ok((
                code.code().unwrap_or(1),
                line.chars().take(600).collect(),
                false,
            ));
        }
    }
    #[cfg(test)]
    if !code.success() {
        eprintln!("{}", text.chars().take(800).collect::<String>());
    }
    if !code.success()
        || summary["passedTests"] != 1
        || summary["failedTests"] != 0
        || summary["result"] != "Passed"
    {
        return Err(ENV);
    }
    Ok((
        0,
        format!(
            "独立模拟器完成 {} 步，含重启与 {} 个断言",
            steps.len(),
            steps.iter().filter(|s| s.op == "expect").count()
        ),
        true,
    ))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn device_contract_is_closed() {
        let plan: Vec<Step> = serde_json::from_value(
            json!([{"op":"restart"},{"op":"expect","target":"label","value":"示例"}]),
        )
        .unwrap();
        assert!(valid(&plan));
        for op in ["shell", "restart", "tap", "expect"] {
            let invalid: Vec<Step> =
                serde_json::from_value(json!([{"op":"restart"},{"op":op,"value":"bad"}])).unwrap();
            assert!(!valid(&invalid));
        }
        assert!(!valid(&plan[1..]));
    }
    #[test]
    #[ignore = "Xcode, ephemeral simulator; fixed local test fixture only"]
    fn trusted_simulator_smoke() {
        let files=BTreeMap::from([("Main.swift".into(),
            "import SwiftUI\n@main struct Demo:App{var body:some Scene{WindowGroup{ Text(\"示例\").accessibilityIdentifier(\"label\") }}}".into())]);
        let steps: Vec<Step> = serde_json::from_value(
            json!([{"op":"restart"},{"op":"expect","target":"label","value":"示例"}]),
        )
        .unwrap();
        let rt = tokio::runtime::Runtime::new().unwrap();
        let result = rt.block_on(run_checked(&files, &steps, || true)).unwrap();
        assert!(result.2, "{}", result.1);
    }
}
