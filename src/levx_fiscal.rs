//! LevxRemoto: envio dos XML fiscais (NF-e / NFC-e) para o painel, junto com o backup.
//!
//! Roda logo depois do backup, no computador "Servidor", com as mesmas opcoes de acesso ao
//! banco (levx-bk-*). Le os XML com o `isql` que fica na mesma pasta do `gbak`, em lotes, e
//! envia ao painel (zstd). Marcador do que ja foi enviado: levx-fx-last. Falha aqui nunca
//! derruba o backup: so grava o motivo em levx-fx-status.

use hbb_common::{config::Config, log};
use serde_json::json;
use std::{fs, path::PathBuf, process::Command};

const PAINEL: &str = "https://painel.remotosuite.com";
const LOTE: usize = 100;
const MARCA: &str = "@@LX@@";

fn opt(k: &str) -> String {
    Config::get_option(k).trim().to_owned()
}

fn status(txt: &str) {
    Config::set_option("levx-fx-status".to_owned(), txt.to_owned());
}

fn achar_isql() -> Option<PathBuf> {
    let gbak = crate::levx_backup::achar_gbak()?;
    let dir = gbak.parent()?;
    let nomes: &[&str] = if cfg!(windows) { &["isql.exe"] } else { &["isql-fb", "isql"] };
    nomes.iter().map(|n| dir.join(n)).find(|p| p.is_file())
}

/// Separa a saida do isql em blocos: (campos antes do XML, XMLs do bloco).
fn blocos(txt: &str) -> Vec<(Vec<String>, Vec<String>)> {
    let mut v = Vec::new();
    for parte in txt.split(MARCA).skip(1) {
        let ini = parte.find('<').unwrap_or(parte.len());
        let campos = parte[..ini].split_whitespace().map(str::to_owned).collect();
        v.push((campos, xmls(&parte[ini..])));
    }
    v
}

fn xmls(mut s: &str) -> Vec<String> {
    let mut v = Vec::new();
    while let Some(i) = s.find('<') {
        s = &s[i..];
        if s.starts_with("<null>") || s.starts_with("<?xml") && !s.contains("?>") {
            s = &s[1..];
            continue;
        }
        let corpo = if s.starts_with("<?") { s.find("?>").map(|p| &s[p + 2..]).unwrap_or("") } else { s };
        let Some(raiz_ini) = corpo.find('<') else { break };
        let nome: String = corpo[raiz_ini + 1..]
            .chars()
            .take_while(|c| !c.is_whitespace() && *c != '>' && *c != '/')
            .collect();
        if nome.is_empty() {
            s = &s[1..];
            continue;
        }
        let fim = format!("</{nome}>");
        match s.find(&fim) {
            Some(p) => {
                v.push(s[..p + fim.len()].to_owned());
                s = &s[p + fim.len()..];
            }
            None => break,
        }
    }
    v
}

struct Acesso {
    isql: PathBuf,
    user: String,
    pass: String,
    alvo: String,
}

fn acesso() -> Result<Acesso, String> {
    let db = opt("levx-bk-db");
    if db.is_empty() {
        return Err("caminho do banco nao configurado".into());
    }
    let isql = achar_isql().ok_or("isql.exe nao encontrado ao lado do gbak")?;
    let host = { let h = opt("levx-bk-host"); if h.is_empty() { "localhost".to_owned() } else { h } };
    let user = { let u = opt("levx-bk-user"); if u.is_empty() { "SYSDBA".to_owned() } else { u } };
    let alvo = if db.contains(':') && db.chars().nth(1) != Some(':') { db } else { format!("{host}:{db}") };
    Ok(Acesso { isql, user, pass: Config::get_option("levx-bk-pass"), alvo })
}

fn consulta(a: &Acesso, sql: &str) -> Result<String, String> {
    let dir = std::env::temp_dir().join("levx-fx");
    fs::create_dir_all(&dir).map_err(|e| format!("pasta temporaria: {e}"))?;
    let (ent, sai) = (dir.join("q.sql"), dir.join("q.txt"));
    fs::write(&ent, format!("set heading off;\nset blobdisplay all;\n{sql}\n")).map_err(|e| e.to_string())?;
    let _ = fs::remove_file(&sai);
    let mut cmd = Command::new(&a.isql);
    // Batch mode makes SQL/metadata errors fail the process instead of looking
    // like an empty query result, which previously produced a false "OK".
    cmd.args(["-b", "-user", &a.user, "-password", &a.pass, "-ch", "WIN1252", "-i"]).arg(&ent).arg("-o").arg(&sai).arg(&a.alvo);
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        cmd.creation_flags(0x0800_0000);
    }
    let out = cmd.output().map_err(|e| format!("nao foi possivel rodar o isql: {e}"));
    let txt = fs::read(&sai).map(|b| String::from_utf8_lossy(&b).into_owned()).unwrap_or_default();
    let _ = fs::remove_file(&ent);
    let _ = fs::remove_file(&sai);
    let out = out?;
    if !out.status.success() {
        // isql writes many SQL errors to its -o file, not stderr. Include both so
        // a failed query cannot be mistaken for a successful empty scan.
        let msg = format!("{}\n{}", txt, String::from_utf8_lossy(&out.stderr))
            .replace(&a.pass, "***");
        return Err(format!("isql falhou: {}", msg.chars().take(240).collect::<String>().trim()));
    }
    Ok(txt)
}

fn enviar_lote(cli: &reqwest::blocking::Client, rid: &str, tok: &str, docs: &[serde_json::Value]) -> Result<usize, String> {
    let corpo = serde_json::to_vec(&json!({ "docs": docs })).map_err(|e| e.to_string())?;
    let z = zstd::stream::encode_all(&corpo[..], 6).map_err(|e| format!("compactar: {e}"))?;
    let r = cli
        .post(format!("{PAINEL}/api/agent/fiscal"))
        .header("Content-Type", "application/octet-stream")
        .header("X-Rid", rid)
        .header("X-Token", tok)
        .body(z)
        .send()
        .map_err(|e| format!("envio: {e}"))?;
    let status = r.status();
    let body = r.text().map_err(|e| format!("resposta do painel: {e}"))?;
    if !status.is_success() {
        return Err(format!("painel recusou os XML ({status}): {}", body.chars().take(180).collect::<String>()));
    }
    let resposta: serde_json::Value = serde_json::from_str(&body)
        .map_err(|_| format!("resposta inesperada do painel: {}", body.chars().take(180).collect::<String>()))?;
    let invalidos = resposta.get("invalidos").and_then(|v| v.as_u64()).unwrap_or(0);
    if invalidos > 0 {
        return Err(format!("painel recebeu, mas rejeitou {invalidos} XML por formato ou chave invalida; marcador mantido para tentar novamente"));
    }
    resposta.get("novos").and_then(|v| v.as_u64()).map(|n| n as usize)
        .ok_or_else(|| format!("painel nao confirmou o recebimento dos XML: {}", body.chars().take(180).collect::<String>()))
}

/// Le ate `LOTE` linhas com `id > desde`, envia e devolve o maior id lido (None = acabou).
fn passo(cli: &reqwest::blocking::Client, rid: &str, tok: &str, a: &Acesso, sql: &str, desde: i64) -> Result<Option<(i64, usize, usize)>, String> {
    let txt = consulta(a, &sql.replace("{ID}", &desde.to_string()).replace("{N}", &LOTE.to_string()))?;
    let mut docs = Vec::new();
    let mut maior = None;
    for (c, xs) in blocos(&txt) {
        let (Some(lado), Some(id)) = (c.first(), c.get(1).and_then(|s| s.parse::<i64>().ok())) else { continue };
        let canc = c.get(2).map(|s| s == "1").unwrap_or(false);
        maior = maior.max(Some(id));
        for (i, x) in xs.into_iter().enumerate() {
            docs.push(json!({ "s": lado, "c": canc && i == 0, "x": x }));
        }
    }
    let Some(maior) = maior else {
        return Ok(None);
    };
    let total = docs.len();
    if total == 0 {
        return Err("Firebird retornou notas, mas o agente nao conseguiu extrair os XML; marcador mantido para tentar novamente".to_owned());
    }
    let novos = enviar_lote(cli, rid, tok, &docs)?;
    Ok(Some((maior, total, novos)))
}

const SQL_SAIDA: &str = "select first {N} '@@LX@@', iif(nf.nf_entrada_saida = 'S', 'S', 'E'), t.nfe_notafiscal, iif(t.nfe_data_hora_canc is null, 0, 1), t.nfe_xml, t.nfe_xml_canc, t.nfe_xml_cce from tb_nota_fiscal_nfe t join tb_nota_fiscal nf on nf.nf_id = t.nfe_notafiscal and nf.nf_empresa = t.nfe_empresa where t.nfe_notafiscal > {ID} and t.nfe_xml is not null order by t.nfe_notafiscal;";
const SQL_RECENTE: &str = "select first {N} '@@LX@@', iif(nf.nf_entrada_saida = 'S', 'S', 'E'), t.nfe_notafiscal, iif(t.nfe_data_hora_canc is null, 0, 1), t.nfe_xml, t.nfe_xml_canc, t.nfe_xml_cce from tb_nota_fiscal_nfe t join tb_nota_fiscal nf on nf.nf_id = t.nfe_notafiscal and nf.nf_empresa = t.nfe_empresa where t.nfe_notafiscal > {ID} and t.nfe_xml is not null and (t.nfe_data_hora_trans >= dateadd(-60 day to current_date) or t.nfe_data_hora_canc >= dateadd(-60 day to current_date)) order by t.nfe_notafiscal;";
const SQL_ENTRADA: &str = "select first {N} '@@LX@@', 'E', d.nfd_id, 0, d.nfd_xml from tb_nota_fiscal_destinada d where d.nfd_id > {ID} and d.nfd_xml_completo = 'S' and d.nfd_xml is not null order by d.nfd_id;";

fn marcador() -> (i64, i64) {
    let m = opt("levx-fx-last");
    let mut it = m.split(';').map(|p| p.parse::<i64>().unwrap_or(0));
    (it.next().unwrap_or(0), it.next().unwrap_or(0))
}

fn varrer(cli: &reqwest::blocking::Client, rid: &str, tok: &str) -> Result<(usize, usize), String> {
    let a = acesso()?;
    let (mut s, mut e) = marcador();
    let (mut xmls, mut novos) = (0, 0);
    while let Some((m, lidos, aceitos)) = passo(cli, rid, tok, &a, SQL_SAIDA, s)? {
        s = m;
        xmls += lidos;
        novos += aceitos;
        Config::set_option("levx-fx-last".to_owned(), format!("{s};{e}"));
    }
    while let Some((m, lidos, aceitos)) = passo(cli, rid, tok, &a, SQL_ENTRADA, e)? {
        e = m;
        xmls += lidos;
        novos += aceitos;
        Config::set_option("levx-fx-last".to_owned(), format!("{s};{e}"));
    }
    // notas antigas que mudaram (cancelamento, CCe): o painel ignora o que ja tem
    let mut r = 0;
    while let Some((m, lidos, aceitos)) = passo(cli, rid, tok, &a, SQL_RECENTE, r)? {
        r = m;
        xmls += lidos;
        novos += aceitos;
    }
    Ok((xmls, novos))
}

/// Chamado pelo backup, depois de terminar (com sucesso ou nao).
pub fn enviar(cli: &reqwest::blocking::Client, rid: &str, tok: &str) {
    match varrer(cli, rid, tok) {
        Ok((lidos, novos)) => {
            log::info!("levx: varredura fiscal concluida ({lidos} XML lidos, {novos} novos no painel)");
            let detalhe = if lidos == 0 { "nenhum XML encontrado no banco".to_owned() }
                else { format!("{lidos} XML lidos; {novos} documentos novos no portal") };
            status(&format!("OK em {}: {detalhe}", chrono::Local::now().format("%d/%m %H:%M")));
        }
        Err(e) => {
            log::warn!("levx: envio de XML falhou: {e}");
            status(&format!("Falhou em {}: {e}", chrono::Local::now().format("%d/%m %H:%M")));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn separa_blocos_e_xmls() {
        let t = "\n@@LX@@ S 12 1 <?xml version=\"1.0\"?><nfeProc><NFe><a>1</a></NFe></nfeProc>\n<procEventoNFe><x/></procEventoNFe> <null>\n@@LX@@ E 13 0 <nfeProc></nfeProc> <null> <null>\n";
        let b = blocos(t);
        assert_eq!(b.len(), 2);
        assert_eq!(b[0].0, vec!["S", "12", "1"]);
        assert_eq!(b[0].1.len(), 2);
        assert!(b[0].1[0].starts_with("<?xml"));
        assert!(b[0].1[1].starts_with("<procEventoNFe>"));
        assert_eq!(b[1].1, vec!["<nfeProc></nfeProc>"]);
    }
}
