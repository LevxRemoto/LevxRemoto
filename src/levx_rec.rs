// LevxRemoto: gravacao da sessao (audio + cliques) e renderizacao final com ffmpeg.
// Este modulo nao depende de nada do RustDesk, de proposito.
use std::{
    fs::{self, File},
    io::{BufRead, BufReader, BufWriter, Read, Write},
    path::{Path, PathBuf},
    process::{Command, Stdio},
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Mutex,
    },
    time::{Instant, SystemTime, UNIX_EPOCH},
};

use crate::levx_cursor::CURSOR_PNG;

struct Rec {
    dir: PathBuf,
    base: String,
    id: String,
    t0: Instant,
    start_ms: u64,
    pcm: Option<BufWriter<File>>,
    pcm_frames: u64, // amostras por canal ja escritas
    rate: u32,
    channels: u16,
    events: BufWriter<File>,
    last_move_ms: u64,
    // microfone do tecnico (opcional)
    mic_stop: Option<Arc<AtomicBool>>,
    mic_thread: Option<std::thread::JoinHandle<()>>,
    mic_rate: u32,
    mic_ch: u16,
    mic_erro: String,
}

static REC: Mutex<Option<Rec>> = Mutex::new(None);

fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

fn lock() -> std::sync::MutexGuard<'static, Option<Rec>> {
    match REC.lock() {
        Ok(g) => g,
        Err(p) => p.into_inner(),
    }
}

/// Comeca a anotar audio e cliques. dir e a pasta das gravacoes.
pub fn start(dir: &str, id: &str) {
    let dir = PathBuf::from(dir);
    if fs::create_dir_all(&dir).is_err() {
        return;
    }
    // varias telas pedem para gravar quase juntas: vale a primeira
    let recente = lock().as_ref().map_or(false, |r| r.t0.elapsed().as_secs() < 3);
    if recente {
        return;
    }
    stop(); // fecha uma gravacao antiga que ficou aberta
    let start_ms = now_ms();
    let base = format!("levx-{}", start_ms);
    let ev = match File::create(dir.join(format!("{}.events.csv", base))) {
        Ok(f) => f,
        Err(_) => return,
    };
    let mut g = lock();
    *g = Some(Rec {
        dir,
        base,
        id: id.to_string(),
        t0: Instant::now(),
        start_ms,
        pcm: None,
        pcm_frames: 0,
        rate: 0,
        channels: 0,
        events: BufWriter::new(ev),
        last_move_ms: 0,
        mic_stop: None,
        mic_thread: None,
        mic_rate: 0,
        mic_ch: 0,
        mic_erro: String::new(),
    });
}

/// Para de anotar e grava o arquivo de dados (json) ao lado do video.
pub fn stop() {
    let mut g = lock();
    if let Some(mut r) = g.take() {
        if let Some(st) = r.mic_stop.take() {
            st.store(true, Ordering::Relaxed);
        }
        if let Some(h) = r.mic_thread.take() {
            let _ = h.join();
        }
        let _ = r.events.flush();
        if let Some(p) = r.pcm.as_mut() {
            let _ = p.flush();
        }
        let meta = serde_json::json!({
            "id": r.id,
            "start_ms": r.start_ms,
            "stop_ms": now_ms(),
            "audio_rate": r.rate,
            "audio_channels": r.channels,
            "has_audio": r.pcm.is_some(),
            "has_mic": r.mic_rate > 0 && r.mic_ch > 0,
            "mic_rate": r.mic_rate,
            "mic_channels": r.mic_ch,
            "mic_erro": r.mic_erro,
        });
        let _ = fs::write(r.dir.join(format!("{}.json", r.base)), meta.to_string());
    }
}

/// Liga a captura do microfone do tecnico (nome do aparelho; vazio = sem microfone).
/// Chamar logo depois de start().
pub fn mic(nome: &str) {
    if nome.trim().is_empty() || nome == "__nenhum__" {
        return;
    }
    let mut g = lock();
    let r = match g.as_mut() {
        Some(r) => r,
        None => return,
    };
    if r.mic_stop.is_some() {
        return;
    }
    let stop = Arc::new(AtomicBool::new(false));
    let dest = r.dir.join(format!("{}.mic.pcm", r.base));
    match micimpl::abrir(nome.to_string(), dest, stop.clone(), r.t0) {
        Ok((h, rate, ch)) => {
            r.mic_stop = Some(stop);
            r.mic_thread = Some(h);
            r.mic_rate = rate;
            r.mic_ch = ch;
        }
        Err(e) => {
            r.mic_erro = e;
        }
    }
}

/// Audio decodificado do cliente (f32 intercalado).
pub fn audio(samples: &[f32], rate: u32, channels: u16) {
    if samples.is_empty() || rate == 0 || channels == 0 {
        return;
    }
    let mut g = lock();
    let r = match g.as_mut() {
        Some(r) => r,
        None => return,
    };
    if r.pcm.is_none() {
        match File::create(r.dir.join(format!("{}.audio.pcm", r.base))) {
            Ok(f) => {
                r.pcm = Some(BufWriter::new(f));
                r.rate = rate;
                r.channels = channels;
                r.pcm_frames = 0;
            }
            Err(_) => return,
        }
    }
    if r.rate != rate || r.channels != channels {
        return; // formato mudou no meio: ignora
    }
    let chunk = (samples.len() / channels as usize) as u64;
    let elapsed_ms = r.t0.elapsed().as_millis() as u64;
    let expected = elapsed_ms * rate as u64 / 1000;
    let w = r.pcm.as_mut().unwrap();
    // preenche silencio se o audio parou de chegar (mantem o som alinhado com o video)
    if r.pcm_frames + chunk + (rate as u64 / 20) < expected {
        let pad = expected - chunk - r.pcm_frames;
        let zeros = vec![0u8; (pad as usize) * channels as usize * 2];
        let _ = w.write_all(&zeros);
        r.pcm_frames += pad;
    }
    let mut buf = Vec::with_capacity(samples.len() * 2);
    for s in samples {
        let v = (s.max(-1.0).min(1.0) * 32767.0) as i16;
        buf.extend_from_slice(&v.to_le_bytes());
    }
    let _ = w.write_all(&buf);
    r.pcm_frames += chunk;
}

/// Evento do mouse como vai para o computador remoto. mask: tipo (3 bits) | botao << 3
pub fn mouse(mask: i32, x: i32, y: i32) {
    let mut g = lock();
    let r = match g.as_mut() {
        Some(r) => r,
        None => return,
    };
    let ms = r.t0.elapsed().as_millis() as u64;
    let kind = match mask & 0x7 {
        0 => {
            if ms < r.last_move_ms + 15 {
                return;
            }
            r.last_move_ms = ms;
            'm'
        }
        1 => 'd',
        2 => 'u',
        _ => return,
    };
    let _ = writeln!(r.events, "{},{},{},{},{}", ms, kind, x, y, mask >> 3);
}

// ---------------------------------------------------------------- renderizacao

#[derive(Clone, Copy)]
struct Ev {
    t: f64,
    x: f64,
    y: f64,
    down: bool,
}

fn read_events(path: &Path) -> Vec<Ev> {
    let mut out = Vec::new();
    if let Ok(f) = File::open(path) {
        for line in BufReader::new(f).lines().flatten() {
            let p: Vec<&str> = line.split(',').collect();
            if p.len() < 4 {
                continue;
            }
            let (ms, x, y) = match (p[0].parse::<f64>(), p[2].parse::<f64>(), p[3].parse::<f64>()) {
                (Ok(a), Ok(b), Ok(c)) => (a, b, c),
                _ => continue,
            };
            let down = p[1] == "d";
            if p[1] == "d" || p[1] == "u" || p[1] == "m" {
                out.push(Ev { t: ms / 1000.0, x, y, down });
            }
        }
    }
    out
}

fn smooth(s: f64) -> f64 {
    let s = s.max(0.0).min(1.0);
    s * s * (3.0 - 2.0 * s)
}

// LevxRemoto: tempos e curva do zoom (estilo OpenScreen: arranca e freia devagar)
const ZOOM_MAX: f64 = 1.75; // ampliacao maxima
const ZOOM_ANTES: f64 = 0.8; // comeca a ampliar antes do clique
const ZOOM_ENTRADA: f64 = 1.0; // duracao da entrada
const ZOOM_PARADO: f64 = 1.0; // tempo ampliado depois do clique
const ZOOM_SAIDA: f64 = 0.8; // duracao da saida
const ZOOM_JUNTAR: f64 = 0.3; // cliques com menos que isso entre um zoom e outro ficam juntos

/// 0 -> 1 com partida suave e freada longa
fn suave(s: f64) -> f64 {
    let g = smooth(s);
    1.0 - (1.0 - g) * (1.0 - g) * (1.0 - g)
}

/// grupos de cliques: (inicio, fim) em segundos
fn zoom_segments(evs: &[Ev], dur: f64) -> Vec<(f64, f64)> {
    let mut segs: Vec<(f64, f64)> = Vec::new();
    for e in evs.iter().filter(|e| e.down) {
        let a = (e.t - ZOOM_ANTES).max(0.0);
        let b = e.t + ZOOM_PARADO + ZOOM_SAIDA;
        if let Some(l) = segs.last_mut() {
            if a <= l.1 + ZOOM_JUNTAR {
                l.1 = b;
                continue;
            }
        }
        segs.push((a, b));
    }
    for s in segs.iter_mut() {
        if s.1 > dur {
            s.1 = dur;
        }
    }
    segs
}

fn zoom_at(segs: &[(f64, f64)], t: f64, zmax: f64) -> f64 {
    let mut m: f64 = 0.0;
    for &(a, b) in segs {
        if t < a - 0.01 || t > b + 0.01 {
            continue;
        }
        let v = suave((t - a) / ZOOM_ENTRADA) * suave((b - t) / ZOOM_SAIDA);
        if v > m {
            m = v;
        }
    }
    1.0 + (zmax - 1.0) * m
}

fn parse_info(stderr: &str) -> Option<(u32, u32, f64)> {
    // Duration: 00:04:12.34 ... Stream #0:0: Video: vp9 ..., 1920x1080 ...
    let mut dur = 0.0;
    if let Some(i) = stderr.find("Duration: ") {
        let s = &stderr[i + 10..];
        let t: String = s.chars().take_while(|c| c.is_ascii_digit() || *c == ':' || *c == '.').collect();
        let p: Vec<&str> = t.split(':').collect();
        if p.len() == 3 {
            dur = p[0].parse::<f64>().unwrap_or(0.0) * 3600.0
                + p[1].parse::<f64>().unwrap_or(0.0) * 60.0
                + p[2].parse::<f64>().unwrap_or(0.0);
        }
    }
    for line in stderr.lines() {
        if line.contains("Video:") {
            let bytes: Vec<char> = line.chars().collect();
            let mut i = 0;
            while i < bytes.len() {
                if bytes[i].is_ascii_digit() && (i == 0 || !bytes[i - 1].is_ascii_alphanumeric()) {
                    let mut j = i;
                    while j < bytes.len() && bytes[j].is_ascii_digit() {
                        j += 1;
                    }
                    if j < bytes.len() && bytes[j] == 'x' {
                        let mut k = j + 1;
                        while k < bytes.len() && bytes[k].is_ascii_digit() {
                            k += 1;
                        }
                        let w: String = bytes[i..j].iter().collect();
                        let h: String = bytes[j + 1..k].iter().collect();
                        if let (Ok(w), Ok(h)) = (w.parse::<u32>(), h.parse::<u32>()) {
                            if w >= 64 && h >= 64 {
                                return Some((w, h, dur));
                            }
                        }
                    }
                    i = j.max(i + 1);
                } else {
                    i += 1;
                }
            }
        }
    }
    None
}

fn even(v: f64) -> i64 {
    let n = v.round() as i64;
    n - (n % 2)
}

fn find_ffmpeg() -> PathBuf {
    if let Ok(p) = std::env::var("LEVX_FFMPEG") {
        return PathBuf::from(p);
    }
    if let Ok(exe) = std::env::current_exe() {
        if let Some(d) = exe.parent() {
            let c = d.join(if cfg!(windows) { "ffmpeg.exe" } else { "ffmpeg" });
            if c.exists() {
                return c;
            }
        }
    }
    PathBuf::from("ffmpeg")
}

fn cmd(p: &Path) -> Command {
    let mut c = Command::new(p);
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        c.creation_flags(0x08000000); // sem janela preta
    }
    c
}

fn write_progress(base: &Path, pct: i32) {
    let _ = fs::write(base.with_extension("progress"), pct.to_string());
}

fn write_result(base: &Path, s: &str) {
    let _ = fs::write(base.with_extension("result"), s);
}

pub struct Opts {
    pub zoom: bool,
    pub cursor: bool,
    pub audio: bool,
    pub mic: bool,
    pub ruido: bool,
    pub ganho: u32, // 100 = normal
    pub quality: String, // "wa" | "alta" | "orig"
}

/// meta_path = caminho do arquivo levx-XXXX.json. Escreve .progress e .result ao lado.
pub fn render(meta_path: &str, o: &Opts) -> Result<PathBuf, String> {
    let meta_p = PathBuf::from(meta_path);
    let dir = meta_p.parent().ok_or("pasta invalida")?.to_path_buf();
    let stem = meta_p.file_stem().and_then(|s| s.to_str()).ok_or("nome invalido")?.to_string();
    let base = dir.join(&stem);
    write_progress(&base, 0);
    let meta: serde_json::Value = serde_json::from_str(&fs::read_to_string(&meta_p).map_err(|e| e.to_string())?)
        .map_err(|e| e.to_string())?;
    let start_ms = meta["start_ms"].as_u64().unwrap_or(0);
    let stop_ms = meta["stop_ms"].as_u64().unwrap_or(0);
    let rate = meta["audio_rate"].as_u64().unwrap_or(0);
    let ch = meta["audio_channels"].as_u64().unwrap_or(0);
    let has_audio = meta["has_audio"].as_bool().unwrap_or(false) && rate > 0 && ch > 0;
    let mic_rate = meta["mic_rate"].as_u64().unwrap_or(0);
    let mic_ch = meta["mic_channels"].as_u64().unwrap_or(0);
    let has_mic = meta["has_mic"].as_bool().unwrap_or(false) && mic_rate > 0 && mic_ch > 0;

    // video original: o arquivo webm/mp4 mais novo gravado durante a sessao
    let mut video: Option<(u64, PathBuf)> = None;
    for e in fs::read_dir(&dir).map_err(|e| e.to_string())?.flatten() {
        let p = e.path();
        let ext = p.extension().and_then(|s| s.to_str()).unwrap_or("").to_lowercase();
        let name = p.file_name().and_then(|s| s.to_str()).unwrap_or("").to_string();
        if !(ext == "webm" || ext == "mp4") || name.contains("-final") || name.starts_with("levx-") {
            continue;
        }
        if let Ok(m) = e.metadata().and_then(|m| m.modified()) {
            let ms = m.duration_since(UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0);
            if ms + 5000 >= start_ms && ms <= stop_ms + 60000 {
                if video.as_ref().map_or(true, |v| ms > v.0) {
                    video = Some((ms, p));
                }
            }
        }
    }
    let video = video.ok_or("Nao achei o video da gravacao.")?.1;

    let ff = find_ffmpeg();
    let probe = cmd(&ff).args(["-hide_banner", "-i"]).arg(&video).output().map_err(|e| format!("ffmpeg nao encontrado: {}", e))?;
    let info = String::from_utf8_lossy(&probe.stderr).to_string();
    let (w, h, dur) = parse_info(&info).ok_or("Nao consegui ler o tamanho do video.")?;
    let (w, h) = (w as f64, h as f64);

    let evs = read_events(&base.with_extension("events.csv"));
    let use_cursor = o.cursor && !evs.is_empty();
    let segs = if o.zoom { zoom_segments(&evs, dur) } else { Vec::new() };
    let use_zoom = !segs.is_empty();

    // tamanho de saida
    let (max_h, crf, maxrate, abr) = match o.quality.as_str() {
        "alta" => (1440.0, 22, "3300k", "128k"),
        "orig" => (h, 17, "12000k", "160k"),
        _ => (1080.0, 27, "1250k", "64k"),
    };
    let scale = if h > max_h { max_h / h } else { 1.0 };
    let (ow, oh) = (even(w * scale), even(h * scale));
    let cur_px = even((oh as f64 * 0.045).max(24.0));

    // ---- decodifica o original, aplica zoom + cursor quadro a quadro e codifica ----
    let log_path = base.with_extension("ffmpeg.log");
    let sw = w as usize;
    let sh = h as usize;
    let fps = 30.0f64;
    let total_frames = ((dur * fps).ceil() as usize).max(1);

    // sprite do cursor (RGBA) pelo proprio ffmpeg
    let mut sprite: Vec<u8> = Vec::new();
    let mut sp_w = 0usize;
    let mut sp_h = 0usize;
    if use_cursor {
        let cur_path = base.with_extension("cursor.png");
        fs::write(&cur_path, CURSOR_PNG).map_err(|e| e.to_string())?;
        let out = cmd(&ff)
            .args(["-v", "error", "-i"]).arg(&cur_path)
            .args(["-vf", &format!("scale={}:{}:flags=lanczos", cur_px, cur_px), "-f", "rawvideo", "-pix_fmt", "rgba", "-"])
            .output().map_err(|e| e.to_string())?;
        let _ = fs::remove_file(&cur_path);
        if out.stdout.len() == (cur_px * cur_px * 4) as usize {
            sprite = out.stdout;
            sp_w = cur_px as usize;
            sp_h = cur_px as usize;
        }
    }
    let use_cursor = use_cursor && !sprite.is_empty();

    let mut dec = cmd(&ff);
    dec.args(["-v", "error", "-i"]).arg(&video);
    dec.args(["-vf", "fps=30", "-f", "rawvideo", "-pix_fmt", "rgb24", "-"]);
    dec.stdout(Stdio::piped()).stderr(Stdio::null());
    let mut dec_child = dec.spawn().map_err(|e| format!("falha ao iniciar o ffmpeg: {}", e))?;
    let mut dec_out = dec_child.stdout.take().ok_or("sem saida do decodificador")?;

    let out = dir.join(format!("{}-final.mp4", stem));
    let pcm = base.with_extension("audio.pcm");
    let use_audio = o.audio && has_audio && pcm.exists();
    let micpcm = base.with_extension("mic.pcm");
    let use_mic = o.mic && has_mic && micpcm.exists();
    let maxrate_n: i64 = maxrate.trim_end_matches('k').parse().unwrap_or(1250);
    let mut enc = cmd(&ff);
    enc.args(["-y", "-hide_banner", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s"]);
    enc.arg(format!("{}x{}", ow, oh));
    enc.args(["-r", "30", "-i", "-"]);
    let abr_k: u64 = abr.trim_end_matches('k').parse().unwrap_or(64);
    let mut idx_cli: Option<usize> = None;
    let mut idx_mic: Option<usize> = None;
    let mut prox = 1usize;
    if use_audio {
        enc.args(["-f", "s16le", "-ar", &rate.to_string(), "-ac", &ch.to_string(), "-i"]).arg(&pcm);
        idx_cli = Some(prox);
        prox += 1;
    }
    if use_mic {
        let mic2 = base.with_extension("mic2.pcm");
        let (mut m_in, mut m_rate, mut m_ch) = (micpcm.clone(), mic_rate, mic_ch);
        if o.ruido || o.ganho != 100 {
            if tratar_mic(&micpcm, &mic2, mic_rate as u32, mic_ch as usize, o.ruido, o.ganho as f32 / 100.0).is_ok() {
                m_in = mic2;
                m_rate = 48000;
                m_ch = 1;
            }
        }
        enc.args(["-f", "s16le", "-ar", &m_rate.to_string(), "-ac", &m_ch.to_string(), "-i"]).arg(&m_in);
        idx_mic = Some(prox);
    }
    match (idx_cli, idx_mic) {
        (Some(a), Some(m)) => {
            let filtro = format!(
                "[{a}:a]aresample=48000,aformat=channel_layouts=stereo[ca];[{m}:a]aresample=48000,aformat=channel_layouts=stereo[ma];[ca][ma]amix=inputs=2:duration=longest:normalize=0[aout]",
                a = a,
                m = m
            );
            enc.args(["-filter_complex", &filtro, "-map", "0:v", "-map", "[aout]", "-c:a", "aac", "-ar", "48000", "-b:a", &format!("{}k", abr_k.max(96))]);
        }
        (Some(a), None) => {
            let abr_k = abr_k.min(80 * ch.max(1));
            enc.args(["-map", "0:v", "-map", &format!("{}:a", a), "-c:a", "aac", "-ar", "48000", "-b:a", &format!("{}k", abr_k)]);
        }
        (None, Some(m)) => {
            let abr_k = abr_k.min(80 * mic_ch.max(1));
            enc.args(["-map", "0:v", "-map", &format!("{}:a", m), "-c:a", "aac", "-ar", "48000", "-b:a", &format!("{}k", abr_k)]);
        }
        (None, None) => {
            enc.args(["-map", "0:v", "-an"]);
        }
    }
    enc.args([
        "-c:v", "libx264", "-preset", "medium", "-crf", &crf.to_string(),
        "-maxrate", maxrate, "-bufsize", &format!("{}k", maxrate_n * 2),
        "-pix_fmt", "yuv420p", "-movflags", "+faststart", "-shortest",
    ]);
    enc.arg(&out);
    let logf = File::create(&log_path).map_err(|e| e.to_string())?;
    enc.stdin(Stdio::piped()).stdout(Stdio::null()).stderr(Stdio::from(logf));
    let mut enc_child = enc.spawn().map_err(|e| format!("falha ao iniciar o ffmpeg: {}", e))?;
    let mut enc_in = BufWriter::with_capacity(1 << 20, enc_child.stdin.take().ok_or("sem entrada do codificador")?);

    let mut frame = vec![0u8; sw * sh * 3];
    let mut outbuf = vec![0u8; ow as usize * oh as usize * 3];
    let (owu, ohu) = (ow as usize, oh as usize);
    let mut ei = 0usize;
    let (mut mx, mut my) = (w / 2.0, h / 2.0);
    let (mut cx, mut cy) = (w / 2.0, h / 2.0);
    let mut fi = 0usize;
    let mut erro: Option<String> = None;
    let mut scratch = Scratch::default();
    loop {
        if dec_out.read_exact(&mut frame).is_err() {
            break; // fim do video
        }
        let t = fi as f64 / fps;
        while ei < evs.len() && evs[ei].t <= t {
            mx = evs[ei].x;
            my = evs[ei].y;
            ei += 1;
        }
        let z = if use_zoom { zoom_at(&segs, t, ZOOM_MAX) } else { 1.0 };
        let (cw, chh) = (w / z, h / z);
        // a camera segue o mouse de forma suave e nunca deixa o cursor sair do quadro
        cx += (mx - cx) * 0.12;
        cy += (my - cy) * 0.12;
        let (lim_x, lim_y) = (cw * 0.36, chh * 0.36);
        if mx - cx > lim_x { cx = mx - lim_x; }
        if cx - mx > lim_x { cx = mx + lim_x; }
        if my - cy > lim_y { cy = my - lim_y; }
        if cy - my > lim_y { cy = my + lim_y; }
        let x0 = (cx - cw / 2.0).max(0.0).min(w - cw);
        let y0 = (cy - chh / 2.0).max(0.0).min(h - chh);
        resample(&frame, sw, sh, x0, y0, cw, chh, &mut outbuf, owu, ohu, &mut scratch);
        if use_cursor {
            let px = ((mx - x0) * owu as f64 / cw - cur_px as f64 * 0.04).round() as i64;
            let py = ((my - y0) * ohu as f64 / chh - cur_px as f64 * 0.03).round() as i64;
            blend(&mut outbuf, owu, ohu, &sprite, sp_w, sp_h, px, py);
        }
        if enc_in.write_all(&outbuf).is_err() {
            erro = Some("o codificador parou".to_string());
            break;
        }
        fi += 1;
        if fi % 15 == 0 {
            write_progress(&base, ((fi as f64 / total_frames as f64) * 100.0).min(99.0) as i32);
        }
    }
    drop(dec_out);
    let _ = dec_child.kill();
    let _ = dec_child.wait();
    let _ = enc_in.flush();
    drop(enc_in);
    let status = enc_child.wait().map_err(|e| e.to_string())?;
    let ok = erro.is_none() && fi > 0 && status.success() && out.exists() && fs::metadata(&out).map(|m| m.len() > 1000).unwrap_or(false);
    if !ok {
        let err = fs::read_to_string(&log_path).unwrap_or_default();
        let ultimo = err.lines().filter(|l| !l.trim().is_empty()).last().unwrap_or("").to_string();
        let msg = format!(
            "O ffmpeg falhou ({}): {}",
            erro.unwrap_or_else(|| format!("quadros {}", fi)),
            ultimo
        );
        let _ = fs::remove_file(&log_path);
        write_result(&base, &format!("ERRO: {}", msg));
        return Err(msg);
    }
    let _ = fs::remove_file(&log_path);
    for ext in ["audio.pcm", "mic.pcm", "mic2.pcm", "events.csv"] {
        let _ = fs::remove_file(base.with_extension(ext));
    }
    if o.quality != "orig" {
        let _ = fs::remove_file(&video); // o original pesado so e apagado depois de gerar o final
    }
    write_progress(&base, 100);
    write_result(&base, &out.to_string_lossy());
    Ok(out)
}

#[derive(Default)]
struct Scratch {
    tmp: Vec<u8>,
}

fn cubic(t: f32) -> [f32; 4] {
    // Catmull-Rom
    let t2 = t * t;
    let t3 = t2 * t;
    [
        -0.5 * t3 + t2 - 0.5 * t,
        1.5 * t3 - 2.5 * t2 + 1.0,
        -1.5 * t3 + 2.0 * t2 + 0.5 * t,
        0.5 * t3 - 0.5 * t2,
    ]
}

/// Recorta a regiao (x0,y0,cw,ch) do original (RGB24) e ajusta para ow x oh (bicubica, em 2 passadas).
fn resample(src: &[u8], sw: usize, sh: usize, x0: f64, y0: f64, cw: f64, ch: f64, dst: &mut [u8], ow: usize, oh: usize, sc: &mut Scratch) {
    if (cw - sw as f64).abs() < 0.5 && (ch - sh as f64).abs() < 0.5 && ow == sw && oh == sh {
        dst.copy_from_slice(&src[..sw * sh * 3]);
        return;
    }
    // pesos horizontais por coluna de saida
    let mut hx: Vec<(i32, [f32; 4])> = Vec::with_capacity(ow);
    for ox in 0..ow {
        let sx = x0 + (ox as f64 + 0.5) * cw / ow as f64 - 0.5;
        let i = sx.floor();
        hx.push((i as i32, cubic((sx - i) as f32)));
    }
    // linhas de origem necessarias
    let ry0 = ((y0.floor() as i32) - 2).max(0) as usize;
    let ry1 = (((y0 + ch).ceil() as i32) + 3).min(sh as i32 - 1).max(ry0 as i32) as usize;
    let rows = ry1 - ry0 + 1;
    if sc.tmp.len() < rows * ow * 3 {
        sc.tmp.resize(rows * ow * 3, 0);
    }
    let nth = std::thread::available_parallelism().map(|n| n.get()).unwrap_or(2).min(8).max(1);
    let tmp = &mut sc.tmp[..rows * ow * 3];
    // passada horizontal
    {
        let per = (rows + nth - 1) / nth;
        std::thread::scope(|s| {
            for (ci, chunk) in tmp.chunks_mut(per * ow * 3).enumerate() {
                let hx = &hx;
                s.spawn(move || {
                    for (r, row) in chunk.chunks_mut(ow * 3).enumerate() {
                        let sy = ry0 + ci * per + r;
                        let srow = &src[sy * sw * 3..(sy + 1) * sw * 3];
                        for ox in 0..ow {
                            let (i, wt) = &hx[ox];
                            for c in 0..3 {
                                let mut a = 0.0f32;
                                for k in 0..4 {
                                    let xi = (i + k as i32 - 1).max(0).min(sw as i32 - 1) as usize;
                                    a += srow[xi * 3 + c] as f32 * wt[k];
                                }
                                row[ox * 3 + c] = a.max(0.0).min(255.0) as u8;
                            }
                        }
                    }
                });
            }
        });
    }
    // passada vertical
    let tmp = &sc.tmp[..rows * ow * 3];
    let per = (oh + nth - 1) / nth;
    std::thread::scope(|s| {
        for (ci, chunk) in dst.chunks_mut(per * ow * 3).enumerate() {
            s.spawn(move || {
                for (r, row) in chunk.chunks_mut(ow * 3).enumerate() {
                    let oy = ci * per + r;
                    let sy = y0 + (oy as f64 + 0.5) * ch / oh as f64 - 0.5;
                    let i = sy.floor();
                    let wt = cubic((sy - i) as f32);
                    let mut idx = [0usize; 4];
                    for k in 0..4 {
                        let yi = (i as i32 + k as i32 - 1).max(ry0 as i32).min(ry1 as i32) as usize;
                        idx[k] = (yi - ry0) * ow * 3;
                    }
                    for x in 0..ow * 3 {
                        let a = tmp[idx[0] + x] as f32 * wt[0]
                            + tmp[idx[1] + x] as f32 * wt[1]
                            + tmp[idx[2] + x] as f32 * wt[2]
                            + tmp[idx[3] + x] as f32 * wt[3];
                        row[x] = a.max(0.0).min(255.0) as u8;
                    }
                }
            });
        }
    });
}

/// Desenha o sprite RGBA sobre o quadro RGB24 na posicao (px,py) (canto superior esquerdo).
fn blend(dst: &mut [u8], dw: usize, dh: usize, sp: &[u8], sw: usize, sh: usize, px: i64, py: i64) {
    for sy in 0..sh as i64 {
        let y = py + sy;
        if y < 0 || y >= dh as i64 {
            continue;
        }
        for sx in 0..sw as i64 {
            let x = px + sx;
            if x < 0 || x >= dw as i64 {
                continue;
            }
            let s = ((sy as usize) * sw + sx as usize) * 4;
            let a = sp[s + 3] as u32;
            if a == 0 {
                continue;
            }
            let d = ((y as usize) * dw + x as usize) * 3;
            for c in 0..3 {
                let v = (sp[s + c] as u32 * a + dst[d + c] as u32 * (255 - a)) / 255;
                dst[d + c] = v as u8;
            }
        }
    }
}

/// Trata o microfone: mono, 48 kHz, reducao de ruido (nnnoiseless) e ganho. Saida s16le mono 48k.
fn tratar_mic(src: &Path, dst: &Path, rate: u32, ch: usize, ruido: bool, ganho: f32) -> Result<(), String> {
    use std::io::{BufReader, BufWriter, Read, Write};
    let ch = ch.max(1);
    let mut rd = BufReader::new(File::open(src).map_err(|e| e.to_string())?);
    let mut wr = BufWriter::new(File::create(dst).map_err(|e| e.to_string())?);
    let mut den = nnnoiseless::DenoiseState::new();
    let fs = nnnoiseless::DenoiseState::FRAME_SIZE;
    let passo = rate as f64 / 48000.0;
    let mut inp: Vec<f32> = Vec::new();
    let mut pos = 0f64;
    let mut q: Vec<f32> = Vec::new();
    let mut bytes = vec![0u8; 8192 * ch * 2];
    let mut resto: Vec<u8> = Vec::new();
    let mut fora: Vec<u8> = Vec::new();
    let mut saida = [0f32; nnnoiseless::DenoiseState::FRAME_SIZE];
    let mut entrada = [0f32; nnnoiseless::DenoiseState::FRAME_SIZE];
    let mut fim = false;
    while !fim {
        let n = rd.read(&mut bytes).map_err(|e| e.to_string())?;
        if n == 0 {
            fim = true;
        } else {
            resto.extend_from_slice(&bytes[..n]);
        }
        let fr = resto.len() / (2 * ch);
        for i in 0..fr {
            let mut s = 0f32;
            for c in 0..ch {
                let o = (i * ch + c) * 2;
                s += i16::from_le_bytes([resto[o], resto[o + 1]]) as f32;
            }
            inp.push(s / ch as f32);
        }
        resto.drain(..fr * 2 * ch);
        if (passo - 1.0).abs() < 1e-9 {
            q.extend(inp.drain(..));
        } else {
            while pos + 1.0 < inp.len() as f64 {
                let i = pos as usize;
                let f = (pos - i as f64) as f32;
                q.push(inp[i] * (1.0 - f) + inp[i + 1] * f);
                pos += passo;
            }
            let d = (pos as usize).min(inp.len());
            inp.drain(..d);
            pos -= d as f64;
        }
        if fim && !q.is_empty() && q.len() % fs != 0 {
            let falta = fs - q.len() % fs;
            q.extend(std::iter::repeat(0.0).take(falta));
        }
        let mut usados = 0;
        while q.len() - usados >= fs {
            entrada.copy_from_slice(&q[usados..usados + fs]);
            usados += fs;
            if ruido {
                den.process_frame(&mut saida, &entrada);
            } else {
                saida.copy_from_slice(&entrada);
            }
            for v in saida.iter() {
                let mut y = *v / 32768.0 * ganho;
                let a = y.abs();
                if a > 0.8 {
                    y = y.signum() * (0.8 + 0.2 * ((a - 0.8) / 0.2).tanh());
                }
                let s = (y * 32767.0).clamp(-32768.0, 32767.0) as i16;
                fora.extend_from_slice(&s.to_le_bytes());
            }
        }
        q.drain(..usados);
        if !fora.is_empty() {
            wr.write_all(&fora).map_err(|e| e.to_string())?;
            fora.clear();
        }
    }
    wr.flush().map_err(|e| e.to_string())
}

/// Entrada de linha de comando:
///   --levx-render <meta.json> <zoom 0|1> <cursor 0|1> <audio 0|1> <wa|alta|orig> [mic 0|1] [ruido 0|1] [ganho % (100 = normal)]
///   --levx-mics <arquivo de saida>
///   --levx-mictest <arquivo de saida> <nome do microfone>
pub fn cli(args: &[String]) -> i32 {
    match args.get(0).map(|s| s.as_str()) {
        Some("--levx-mics") => return cli_mics(args),
        Some("--levx-mictest") => return cli_mictest(args),
        _ => {}
    }
    if args.len() < 6 {
        return 2;
    }
    let o = Opts {
        zoom: args[2] == "1",
        cursor: args[3] == "1",
        audio: args[4] == "1",
        mic: args.get(6).map_or(false, |m| m == "1"),
        ruido: args.get(7).map_or(false, |m| m == "1"),
        ganho: args.get(8).and_then(|m| m.parse::<u32>().ok()).unwrap_or(100).clamp(50, 600),
        quality: args[5].clone(),
    };
    match render(&args[1], &o) {
        Ok(_) => 0,
        Err(e) => {
            let base = PathBuf::from(&args[1]).with_extension("");
            write_result(&base, &format!("ERRO: {}", e));
            1
        }
    }
}

// ---------------------------------------------------------------------------
// Microfone do tecnico (cpal so existe no Windows e no macOS neste projeto)
// ---------------------------------------------------------------------------
#[cfg(any(target_os = "windows", target_os = "macos"))]
mod micimpl {
    use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
    use std::{
        fs::File,
        io::{BufWriter, Write},
        path::PathBuf,
        sync::{
            atomic::{AtomicBool, Ordering},
            mpsc, Arc, Mutex,
        },
        time::{Duration, Instant},
    };

    /// (lista de microfones, nome do padrao)
    pub fn listar() -> (Vec<String>, String) {
        let host = cpal::default_host();
        let mut v: Vec<String> = Vec::new();
        if let Ok(it) = host.input_devices() {
            for d in it {
                if let Ok(n) = d.name() {
                    if !v.contains(&n) {
                        v.push(n);
                    }
                }
            }
        }
        let padrao = host
            .default_input_device()
            .and_then(|d| d.name().ok())
            .unwrap_or_default();
        (v, padrao)
    }

    fn escolher(host: &cpal::Host, nome: &str) -> Option<cpal::Device> {
        if !nome.is_empty() && nome != "__padrao__" {
            if let Ok(it) = host.input_devices() {
                for d in it {
                    if d.name().ok().as_deref() == Some(nome) {
                        return Some(d);
                    }
                }
            }
        }
        host.default_input_device()
    }

    fn montar<T, F>(
        dev: &cpal::Device,
        cfg: &cpal::SupportedStreamConfig,
        mut sink: F,
    ) -> Result<cpal::Stream, String>
    where
        T: cpal::SizedSample,
        f32: cpal::FromSample<T>,
        F: FnMut(&[f32]) + Send + 'static,
    {
        dev.build_input_stream(
            &cfg.config(),
            move |data: &[T], _: &cpal::InputCallbackInfo| {
                let v: Vec<f32> = data
                    .iter()
                    .map(|s| <f32 as cpal::FromSample<T>>::from_sample_(*s))
                    .collect();
                sink(&v);
            },
            |_e| {},
            None,
        )
        .map_err(|e| e.to_string())
    }

    pub fn abrir(
        nome: String,
        dest: PathBuf,
        stop: Arc<AtomicBool>,
        t0: Instant,
    ) -> Result<(std::thread::JoinHandle<()>, u32, u16), String> {
        let (tx, rx) = mpsc::channel::<Result<(u32, u16), String>>();
        let stop2 = stop.clone();
        let h = std::thread::spawn(move || {
            let host = cpal::default_host();
            let dev = match escolher(&host, &nome) {
                Some(d) => d,
                None => {
                    let _ = tx.send(Err("nenhum microfone encontrado".to_string()));
                    return;
                }
            };
            let cfg = match dev.default_input_config() {
                Ok(c) => c,
                Err(e) => {
                    let _ = tx.send(Err(format!("microfone indisponivel: {}", e)));
                    return;
                }
            };
            let rate = cfg.sample_rate().0;
            let ch = cfg.channels();
            let f = match File::create(&dest) {
                Ok(f) => f,
                Err(e) => {
                    let _ = tx.send(Err(e.to_string()));
                    return;
                }
            };
            let w = Arc::new(Mutex::new(BufWriter::new(f)));
            let w2 = w.clone();
            let mut inicio = true;
            let sink = move |s: &[f32]| {
                let mut g = match w2.lock() {
                    Ok(g) => g,
                    Err(p) => p.into_inner(),
                };
                if inicio {
                    inicio = false;
                    // silencio ate o momento em que o microfone abriu (mantem sincronia)
                    let pad = (t0.elapsed().as_millis() as u64) * rate as u64 / 1000;
                    let z = vec![0u8; (pad as usize) * ch as usize * 2];
                    let _ = g.write_all(&z);
                }
                let mut b: Vec<u8> = Vec::with_capacity(s.len() * 2);
                for x in s {
                    let v = (x.max(-1.0).min(1.0) * 32767.0) as i16;
                    b.extend_from_slice(&v.to_le_bytes());
                }
                let _ = g.write_all(&b);
            };
            let stream = match cfg.sample_format() {
                cpal::SampleFormat::I16 => montar::<i16, _>(&dev, &cfg, sink),
                cpal::SampleFormat::I32 => montar::<i32, _>(&dev, &cfg, sink),
                cpal::SampleFormat::U16 => montar::<u16, _>(&dev, &cfg, sink),
                cpal::SampleFormat::F32 => montar::<f32, _>(&dev, &cfg, sink),
                _ => Err("formato de audio do microfone nao suportado".to_string()),
            };
            let stream = match stream {
                Ok(s) => s,
                Err(e) => {
                    let _ = tx.send(Err(e));
                    return;
                }
            };
            if let Err(e) = stream.play() {
                let _ = tx.send(Err(e.to_string()));
                return;
            }
            let _ = tx.send(Ok((rate, ch)));
            while !stop2.load(Ordering::Relaxed) {
                std::thread::sleep(Duration::from_millis(100));
            }
            drop(stream);
            if let Ok(mut g) = w.lock() {
                let _ = g.flush();
            };
        });
        match rx.recv_timeout(Duration::from_secs(3)) {
            Ok(Ok((r, c))) => Ok((h, r, c)),
            Ok(Err(e)) => Err(e),
            Err(_) => {
                stop.store(true, Ordering::Relaxed);
                Err("o microfone nao respondeu".to_string())
            }
        }
    }
}

#[cfg(not(any(target_os = "windows", target_os = "macos")))]
mod micimpl {
    use std::{
        path::PathBuf,
        sync::{atomic::AtomicBool, Arc},
        time::Instant,
    };

    pub fn listar() -> (Vec<String>, String) {
        (Vec::new(), String::new())
    }

    pub fn abrir(
        _nome: String,
        _dest: PathBuf,
        _stop: Arc<AtomicBool>,
        _t0: Instant,
    ) -> Result<(std::thread::JoinHandle<()>, u32, u16), String> {
        Err("microfone nao suportado neste sistema".to_string())
    }
}

/// --levx-mics <arquivo de saida>: grava um JSON com a lista de microfones.
fn cli_mics(args: &[String]) -> i32 {
    if args.len() < 2 {
        return 2;
    }
    let (v, padrao) = micimpl::listar();
    let j = serde_json::json!({ "mics": v, "padrao": padrao });
    let _ = fs::write(&args[1], j.to_string());
    0
}

/// --levx-mictest <arquivo de saida> <nome>: capta 2 segundos e grava "OK <nivel 0-100>" ou "ERRO: ...".
fn cli_mictest(args: &[String]) -> i32 {
    if args.len() < 3 {
        return 2;
    }
    let out = PathBuf::from(&args[1]);
    let tmp = std::env::temp_dir().join("levx-mictest.pcm");
    let stop = Arc::new(AtomicBool::new(false));
    match micimpl::abrir(args[2].clone(), tmp.clone(), stop.clone(), Instant::now()) {
        Ok((h, _r, _c)) => {
            std::thread::sleep(std::time::Duration::from_millis(2000));
            stop.store(true, Ordering::Relaxed);
            let _ = h.join();
            let mut pico: i32 = 0;
            if let Ok(b) = fs::read(&tmp) {
                for c in b.chunks_exact(2) {
                    let v = i16::from_le_bytes([c[0], c[1]]) as i32;
                    if v.abs() > pico {
                        pico = v.abs();
                    }
                }
            }
            let _ = fs::remove_file(&tmp);
            let pct = (pico as f64 / 32767.0 * 100.0).round() as i32;
            let _ = fs::write(&out, format!("OK {}", pct));
            0
        }
        Err(e) => {
            let _ = fs::write(&out, format!("ERRO: {}", e));
            1
        }
    }
}
