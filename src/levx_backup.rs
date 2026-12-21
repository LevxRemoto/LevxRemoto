//! LevxRemoto: backup do banco Firebird (computador "Servidor").
//!
//! O painel diz quais dias/horarios e o agente roda o `gbak` (copia consistente, mesmo com o
//! sistema aberto), comprime e envia para o painel. Computador "Terminal" nao faz nada.
//! Opcoes (gravadas pela tela "Backup" do programa): levx-bk-role (terminal|servidor),
//! levx-bk-db, levx-bk-host, levx-bk-user, levx-bk-pass, levx-bk-gbak.

use hbb_common::{config::Config, log};
use serde_json::{json, Value};
use std::{
    fs,
    io::Write,
    path::{Path, PathBuf},
    process::Command,
    sync::{
        atomic::{AtomicBool, Ordering},
        Mutex,
    },
    time::Duration,
};

const PAINEL: &str = "https://painel.remotosuite.com";

struct Agenda {
    days: Vec<u32>,  // 0 = domingo ... 6 = sabado
    times: Vec<(u32, u32)>,
}

static AGENDA: Mutex<Option<Agenda>> = Mutex::new(None);
static RUN_NOW: AtomicBool = AtomicBool::new(false);
static OCUPADO: AtomicBool = AtomicBool::new(false);

fn opt(k: &str) -> String {
    Config::get_option(k).trim().to_string()
}

/// Trecho "bk" que vai junto com o aviso periodico. So existe se a tela Backup foi configurada.
pub fn corpo() -> Option<Value> {
    let role = opt("levx-bk-role");
    if role != "servidor" && role != "terminal" {
        return None;
    }
    Some(json!({ "role": role, "db": opt("levx-bk-db"), "fb": opt("levx-bk-fbver") }))
}

/// Guarda o que o painel mandou (agenda, "executar agora").
pub fn aplicar(bk: &Value) {
    if bk.get("role").and_then(|r| r.as_str()) != Some("servidor") {
        *AGENDA.lock().unwrap() = None;
        return;
    }
    let days = bk["days"]
        .as_array()
        .map(|a| a.iter().filter_map(|x| x.as_u64()).filter(|d| *d <= 6).map(|d| d as u32).collect())
        .unwrap_or_default();
    let times = bk["times"]
        .as_array()
        .map(|a| {
            a.iter()
                .filter_map(|x| x.as_str())
                .filter_map(|s| {
                    let (h, m) = s.split_once(':')?;
                    let (h, m) = (h.parse::<u32>().ok()?, m.parse::<u32>().ok()?);
                    (h < 24 && m < 60).then_some((h, m))
                })
                .collect()
        })
        .unwrap_or_default();
    *AGENDA.lock().unwrap() = Some(Agenda { days, times });
    if bk.get("run_now").and_then(|r| r.as_bool()) == Some(true) {
        RUN_NOW.store(true, Ordering::SeqCst);
    }
}

fn status(txt: &str) {
    Config::set_option("levx-bk-status".to_owned(), txt.to_owned());
}

pub(crate) fn achar_gbak() -> Option<PathBuf> {
    let manual = opt("levx-bk-gbak");
    if !manual.is_empty() && Path::new(&manual).is_file() {
        return Some(PathBuf::from(manual));
    }
    let nome = if cfg!(windows) { "gbak.exe" } else { "gbak" };
    let mut raizes: Vec<PathBuf> = Vec::new();
    for v in ["ProgramFiles", "ProgramFiles(x86)", "ProgramW6432", "SystemDrive"] {
        if let Ok(p) = std::env::var(v) {
            let p = if v == "SystemDrive" { format!("{p}\\") } else { p };
            raizes.push(PathBuf::from(p));
        }
    }
    // pasta do proprio banco (muitos sistemas trazem o Firebird junto)
    let db = opt("levx-bk-db");
    if let Some(dir) = Path::new(&db).parent() {
        raizes.push(dir.to_path_buf());
        if let Some(pai) = dir.parent() {
            raizes.push(pai.to_path_buf());
        }
    }
    for r in &raizes {
        let Ok(es) = fs::read_dir(r) else { continue };
        for e in es.flatten() {
            let n = e.file_name().to_string_lossy().to_lowercase();
            if !(n.contains("firebird") || n.contains("fb_") || n.contains("fbserver")) {
                continue;
            }
            for sub in ["", "bin"] {
                let c = e.path().join(sub).join(nome);
                if c.is_file() {
                    return Some(c);
                }
            }
        }
        let c = r.join(nome);
        if c.is_file() {
            return Some(c);
        }
    }
    // no PATH
    if let Ok(path) = std::env::var("PATH") {
        for d in std::env::split_paths(&path) {
            let c = d.join(nome);
            if c.is_file() {
                return Some(c);
            }
        }
    }
    None
}

fn fazer_backup(cli: &reqwest::blocking::Client, rid: &str, tok: &str) -> Result<u64, String> {
    let db = opt("levx-bk-db");
    if db.is_empty() {
        return Err("caminho do banco nao configurado".into());
    }
    let gbak = achar_gbak().ok_or("gbak.exe (Firebird) nao encontrado neste computador")?;
    let mut host = opt("levx-bk-host");
    if host.is_empty() {
        host = "localhost".into();
    }
    let user = { let u = opt("levx-bk-user"); if u.is_empty() { "SYSDBA".to_string() } else { u } };
    let pass = Config::get_option("levx-bk-pass");
    let dir = std::env::temp_dir().join("levx-bk");
    fs::create_dir_all(&dir).map_err(|e| format!("pasta temporaria: {e}"))?;
    let fbk = dir.join("banco.fbk");
    let zst = dir.join("banco.fbk.zst");
    let limpar = || {
        let _ = fs::remove_file(&fbk);
        let _ = fs::remove_file(&zst);
    };
    limpar();
    let alvo = if db.contains(':') && db.chars().nth(1) != Some(':') { db.clone() } else { format!("{host}:{db}") };
    let mut cmd = Command::new(&gbak);
    cmd.args(["-b", "-g", "-user", &user, "-password", &pass, &alvo]).arg(&fbk);
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        cmd.creation_flags(0x0800_0000); // sem janela preta
    }
    let out = cmd.output().map_err(|e| format!("nao foi possivel rodar o gbak: {e}"))?;
    if !out.status.success() || !fbk.is_file() {
        let msg = String::from_utf8_lossy(&out.stderr).to_string() + &String::from_utf8_lossy(&out.stdout);
        limpar();
        let msg: String = msg.replace(&pass, "***").chars().take(250).collect();
        return Err(format!("gbak falhou: {}", msg.trim()));
    }
    // comprime
    let r: Result<(), String> = (|| {
        let mut i = fs::File::open(&fbk).map_err(|e| e.to_string())?;
        let mut o = fs::File::create(&zst).map_err(|e| e.to_string())?;
        zstd::stream::copy_encode(&mut i, &mut o, 6).map_err(|e| e.to_string())?;
        o.flush().map_err(|e| e.to_string())
    })();
    let _ = fs::remove_file(&fbk);
    if let Err(e) = r {
        limpar();
        return Err(format!("compactar: {e}"));
    }
    let tam = fs::metadata(&zst).map(|m| m.len()).unwrap_or(0);
    let f = fs::File::open(&zst).map_err(|e| e.to_string())?;
    let resp = cli
        .post(format!("{PAINEL}/api/agent/backup/envio"))
        .header("Content-Type", "application/octet-stream")
        .header("X-Rid", rid)
        .header("X-Token", tok)
        .body(reqwest::blocking::Body::sized(f, tam))
        .send();
    limpar();
    let resp = resp.map_err(|e| format!("envio: {e}"))?;
    if !resp.status().is_success() {
        return Err(format!("painel recusou o envio ({})", resp.status()));
    }
    Ok(tam)
}

fn rodar(cli: &reqwest::blocking::Client, rid: &str, tok: &str) {
    if OCUPADO.swap(true, Ordering::SeqCst) {
        return;
    }
    let ini = chrono::Local::now();
    status("Fazendo backup...");
    match fazer_backup(cli, rid, tok) {
        Ok(t) => {
            log::info!("levx: backup enviado ({t} bytes)");
            status(&format!("OK em {} ({:.1} MB)", ini.format("%d/%m %H:%M"), t as f64 / 1048576.0));
        }
        Err(e) => {
            log::warn!("levx: backup falhou: {e}");
            status(&format!("Falhou em {}: {e}", ini.format("%d/%m %H:%M")));
            let _ = cli
                .post(format!("{PAINEL}/api/agent/backup/resultado"))
                .json(&json!({ "rid": rid, "token": tok, "ok": false, "err": e }))
                .send();
        }
    }
    crate::levx_fiscal::enviar(cli, rid, tok);
    OCUPADO.store(false, Ordering::SeqCst);
}

/// Horario mais recente (hoje) que ja passou e esta dentro da janela de 2 h, ou None.
fn horario_devido(now: chrono::DateTime<chrono::Local>) -> Option<String> {
    use chrono::{Datelike, Timelike};
    let g = AGENDA.lock().unwrap();
    let a = g.as_ref()?;
    if !a.days.contains(&now.weekday().num_days_from_sunday()) {
        return None;
    }
    let min_now = now.hour() * 60 + now.minute();
    let mut melhor: Option<u32> = None;
    for (h, m) in &a.times {
        let t = h * 60 + m;
        if t <= min_now && min_now - t <= 120 && melhor.map_or(true, |b| t > b) {
            melhor = Some(t);
        }
    }
    melhor.map(|t| format!("{}-{:02}:{:02}", now.format("%Y%m%d"), t / 60, t % 60))
}

pub fn start(rid: fn() -> String, tok: fn() -> String) {
    static ONCE: std::sync::Once = std::sync::Once::new();
    ONCE.call_once(move || {
        let r = std::thread::Builder::new().name("levx-backup".into()).spawn(move || {
            let cli = match reqwest::blocking::Client::builder()
                .timeout(Duration::from_secs(3 * 3600))
                .user_agent("LevxRemoto-Cliente")
                .build()
            {
                Ok(c) => c,
                Err(e) => {
                    log::error!("levx: cliente http (backup): {e}");
                    return;
                }
            };
            loop {
                std::thread::sleep(Duration::from_secs(15));
                if opt("levx-bk-role") != "servidor" {
                    continue;
                }
                if RUN_NOW.swap(false, Ordering::SeqCst) {
                    rodar(&cli, &rid(), &tok());
                    continue;
                }
                if let Some(slot) = horario_devido(chrono::Local::now()) {
                    if opt("levx-bk-last") != slot {
                        Config::set_option("levx-bk-last".to_owned(), slot);
                        rodar(&cli, &rid(), &tok());
                    }
                }
            }
        });
        if let Err(e) = r {
            log::error!("levx: nao foi possivel iniciar o backup: {e}");
        }
    });
}
