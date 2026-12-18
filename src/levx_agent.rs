//! LevxRemoto: liga o programa (lado cliente) ao painel.
//!
//! 1. Avisa o painel do ID deste computador (fica "Aguardando cadastro").
//! 2. Quando o computador e cadastrado no painel, recebe uma senha aleatoria, UMA unica vez,
//!    e passa a usa-la como senha permanente.
//! O programa nao carrega nenhum segredo: so o endereco do painel e um token proprio, gerado
//! na primeira execucao, que prova que quem pede a senha e o mesmo programa que se apresentou.

use hbb_common::{config::Config, log};
use serde_json::{json, Value};
use std::{fs, time::Duration};

pub(crate) const PAINEL: &str = "https://painel.remotosuite.com";
const INTERVALO: Duration = Duration::from_secs(30);

pub(crate) fn token() -> String {
    // Derivado do identificador da maquina: e o mesmo no servico do Windows e no programa
    // aberto pelo usuario (antes cada um gerava o seu e o painel recusava o segundo).
    use sha2::{Digest, Sha256};
    let mut h = Sha256::new();
    h.update(b"levxremoto|agente|");
    h.update(hbb_common::get_uuid());
    h.finalize().iter().map(|b| format!("{:02x}", b)).collect()
}

fn aplicar_senha(senha: &str) {
    if Config::set_permanent_password(senha) {
        Config::set_option(
            "verification-method".to_owned(),
            "use-permanent-password".to_owned(),
        );
        Config::set_option("approve-mode".to_owned(), "password".to_owned());
        log::info!("levx: senha do painel aplicada");
    } else {
        log::warn!("levx: nao foi possivel aplicar a senha do painel");
    }
}

fn enviar(
    cli: &reqwest::blocking::Client,
    rota: &str,
    corpo: Value,
) -> Result<Value, Box<dyn std::error::Error>> {
    let resp = cli.post(format!("{PAINEL}{rota}")).json(&corpo).send()?;
    if !resp.status().is_success() {
        return Err(format!("painel respondeu {}", resp.status()).into());
    }
    Ok(resp.json::<Value>()?)
}

fn rodada(cli: &reqwest::blocking::Client, apresentado: &mut bool) -> Result<(), Box<dyn std::error::Error>> {
    let rid = Config::get_id();
    let tok = token();
    if !*apresentado {
        let host = hbb_common::whoami::hostname();
        enviar(cli, "/api/agent/hello", json!({ "rid": rid, "token": tok, "host": host }))?;
        *apresentado = true;
    }
    let mut corpo = json!({ "rid": rid, "token": tok });
    if let Some(bk) = crate::levx_backup::corpo() {
        corpo["bk"] = bk;
    }
    match enviar(cli, "/api/agent/poll", corpo) {
        Ok(v) => {
            if let Some(bk) = v.get("bk").filter(|b| b.is_object()) {
                crate::levx_backup::aplicar(bk);
            }
            if let Some(senha) = v.get("password").and_then(|p| p.as_str()) {
                aplicar_senha(senha);
            }
            if let Some(c) = v.get("cmd").and_then(|c| c.as_str()).filter(|c| !c.is_empty()) {
                crate::levx_info::comando(c);
            }
            Ok(())
        }
        Err(e) => {
            // o painel nao conhece mais este computador (foi removido): se apresenta de novo
            *apresentado = false;
            Err(e)
        }
    }
}

pub fn start() {
    static ONCE: std::sync::Once = std::sync::Once::new();
    ONCE.call_once(|| {
        crate::levx_backup::start(|| Config::get_id(), token);
        crate::levx_info::start(PAINEL, || Config::get_id(), token);
        let r = std::thread::Builder::new()
            .name("levx-agent".into())
            .spawn(|| {
                let cli = match reqwest::blocking::Client::builder()
                    .timeout(Duration::from_secs(20))
                    .user_agent("LevxRemoto-Cliente")
                    .build()
                {
                    Ok(c) => c,
                    Err(e) => {
                        log::error!("levx: cliente http: {e}");
                        return;
                    }
                };
                let mut apresentado = false;
                loop {
                    if let Err(e) = rodada(&cli, &mut apresentado) {
                        log::debug!("levx: {e}");
                    }
                    std::thread::sleep(INTERVALO);
                }
            });
        if let Err(e) = r {
            log::error!("levx: nao foi possivel iniciar o agente: {e}");
        }
    });
}
