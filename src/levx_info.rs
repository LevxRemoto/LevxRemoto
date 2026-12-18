//! LevxRemoto: informacoes do computador, miniatura da tela e comandos vindos do painel.
//!
//! - A cada 6 horas (e ao iniciar) envia ao painel: sistema, processador, memoria, discos,
//!   rede e lista de programas instalados.
//! - A cada 5 minutos envia uma miniatura (JPEG pequeno) da tela. Se nao ha usuario conectado
//!   (tela de login/bloqueada) nao ha o que fotografar e nada e enviado.
//! - Executa os comandos "bloquear" e "reiniciar" que o painel entrega no aviso periodico.
//! Tudo usa o PowerShell do proprio Windows; nao ha nada instalado alem do programa.

use hbb_common::log;
use serde_json::{json, Value};
use std::time::{Duration, Instant};

const INTERVALO_INFO: Duration = Duration::from_secs(6 * 3600);
const INTERVALO_MINI: Duration = Duration::from_secs(5 * 60);
const REPETE_ERRO: Duration = Duration::from_secs(120);

#[cfg(windows)]
const SCRIPT_INFO: &str = r##"
$ErrorActionPreference = 'SilentlyContinue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$os = Get-CimInstance Win32_OperatingSystem
$cs = Get-CimInstance Win32_ComputerSystem
$cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
$bios = Get-CimInstance Win32_BIOS
$gpu = @(Get-CimInstance Win32_VideoController | ForEach-Object { '' + $_.Name + ' / ' + [math]::Round($_.AdapterRAM / 1GB, 2) + ' GB' })
$ram = '' + [math]::Round($cs.TotalPhysicalMemory / 1GB, 2) + ' GB'
$discos = @(Get-CimInstance Win32_DiskDrive | ForEach-Object { '' + $_.Model + ' / ' + [math]::Round($_.Size / 1GB, 2) + ' GB' })
$vols = @(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' | ForEach-Object { '' + $_.DeviceID + ' ' + [math]::Round($_.Size / 1GB, 2) + ' GB (livre ' + [math]::Round($_.FreeSpace / 1GB, 2) + ' GB) ' + $_.FileSystem })
$redes = @(Get-CimInstance Win32_NetworkAdapter -Filter 'PhysicalAdapter=True' | ForEach-Object { $_.Name })
$ips = @(Get-CimInstance Win32_NetworkAdapterConfiguration -Filter 'IPEnabled=True' | ForEach-Object { $_.IPAddress } | Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+$' })
$keys = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
$sw = @(Get-ItemProperty $keys | Where-Object { $_.DisplayName -and -not $_.SystemComponent } | Sort-Object DisplayName -Unique | ForEach-Object { @{ n = '' + $_.DisplayName; v = '' + $_.DisplayVersion; p = '' + $_.Publisher } })
$o = @{
  os = '' + $os.Caption + ' (' + $os.Version + ')'
  arch = '' + $os.OSArchitecture
  user = '' + $env:USERNAME
  pc = '' + $env:COMPUTERNAME
  grupo = '' + $cs.Domain
  modelo = ('' + $cs.Manufacturer + ' ' + $cs.Model).Trim()
  ips = $ips
  cpu = (('' + $cpu.Name) -replace '\s+', ' ').Trim()
  bios = ('' + $bios.Manufacturer + ' - ' + $bios.SMBIOSBIOSVersion).Trim()
  gpu = $gpu
  ram = $ram
  discos = $discos
  volumes = $vols
  redes = $redes
  sw = $sw
}
$o | ConvertTo-Json -Depth 4 -Compress
"##;

#[cfg(windows)]
const SCRIPT_MINI: &str = r##"
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -TypeDefinition 'using System.Runtime.InteropServices; public class LvxD { [DllImport("user32.dll")] public static extern bool SetProcessDPIAware(); }'
[void][LvxD]::SetProcessDPIAware()
$b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
if ($b.Width -lt 100 -or $b.Height -lt 100) { exit 2 }
$bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size)
$g.Dispose()
$w = 400
$h = [int]($b.Height * $w / $b.Width)
$t = New-Object System.Drawing.Bitmap $w, $h
$g2 = [System.Drawing.Graphics]::FromImage($t)
$g2.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
$g2.DrawImage($bmp, 0, 0, $w, $h)
$g2.Dispose()
$enc = [System.Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object { $_.MimeType -eq 'image/jpeg' }
$p = New-Object System.Drawing.Imaging.EncoderParameters 1
$p.Param[0] = [System.Drawing.Imaging.EncoderParameter]::new([System.Drawing.Imaging.Encoder]::Quality, [long]55)
$t.Save($args[0], $enc, $p)
"##;

/// Roda um script do PowerShell (gravado em arquivo temporario) sem abrir janela.
#[cfg(windows)]
fn powershell(nome: &str, script: &str, arg: Option<&str>) -> Option<std::process::Output> {
    use std::os::windows::process::CommandExt;
    let arq = std::env::temp_dir().join(format!("levx-{nome}.ps1"));
    std::fs::write(&arq, script).ok()?;
    let mut cmd = std::process::Command::new("powershell.exe");
    cmd.args(["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File"])
        .arg(&arq);
    if let Some(a) = arg {
        cmd.arg(a);
    }
    cmd.creation_flags(0x0800_0000); // sem janela preta
    let out = cmd.output().ok();
    let _ = std::fs::remove_file(&arq);
    out
}

#[cfg(windows)]
fn coletar_info() -> Option<Value> {
    let out = powershell("info", SCRIPT_INFO, None)?;
    let txt = String::from_utf8_lossy(&out.stdout);
    let txt = txt.trim().trim_start_matches('\u{feff}');
    serde_json::from_str::<Value>(txt).ok()
}

#[cfg(not(windows))]
fn coletar_info() -> Option<Value> {
    None
}

#[cfg(windows)]
fn tirar_miniatura() -> Option<Vec<u8>> {
    let jpg = std::env::temp_dir().join("levx-mini.jpg");
    let _ = std::fs::remove_file(&jpg);
    let out = powershell("mini", SCRIPT_MINI, Some(&jpg.to_string_lossy()))?;
    if !out.status.success() {
        return None;
    }
    let bytes = std::fs::read(&jpg).ok()?;
    let _ = std::fs::remove_file(&jpg);
    (bytes.len() > 200 && bytes.len() < 140 * 1024).then_some(bytes)
}

#[cfg(not(windows))]
fn tirar_miniatura() -> Option<Vec<u8>> {
    None
}

fn enviar_info(cli: &reqwest::blocking::Client, painel: &str, rid: &str, tok: &str) -> bool {
    let Some(info) = coletar_info() else { return false };
    let corpo = json!({ "rid": rid, "token": tok, "info": info });
    match cli.post(format!("{painel}/api/agent/info")).json(&corpo).send() {
        Ok(r) => r.status().is_success(),
        Err(_) => false,
    }
}

fn enviar_miniatura(cli: &reqwest::blocking::Client, painel: &str, rid: &str, tok: &str) -> bool {
    let Some(bytes) = tirar_miniatura() else { return false };
    match cli
        .post(format!("{painel}/api/agent/thumb"))
        .header("x-rid", rid)
        .header("x-token", tok)
        .header("content-type", "image/jpeg")
        .body(bytes)
        .send()
    {
        Ok(r) => r.status().is_success(),
        Err(_) => false,
    }
}

/// Comando que o painel mandou ("lock" ou "restart").
pub fn comando(cmd: &str) {
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        match cmd {
            "lock" => {
                let _ = std::process::Command::new("rundll32.exe")
                    .arg("user32.dll,LockWorkStation")
                    .creation_flags(0x0800_0000)
                    .spawn();
                log::info!("levx: sessao bloqueada a pedido do painel");
            }
            "restart" => {
                let _ = std::process::Command::new("shutdown.exe")
                    .args(["/r", "/t", "15", "/c", "Reinicio solicitado pelo suporte tecnico"])
                    .creation_flags(0x0800_0000)
                    .spawn();
                log::info!("levx: reinicio a pedido do painel");
            }
            _ => {}
        }
    }
    #[cfg(not(windows))]
    {
        let _ = cmd;
    }
}

pub fn start(painel: &'static str, rid: fn() -> String, tok: fn() -> String) {
    let r = std::thread::Builder::new().name("levx-info".into()).spawn(move || {
        let cli = match reqwest::blocking::Client::builder()
            .timeout(Duration::from_secs(40))
            .user_agent("LevxRemoto-Cliente")
            .build()
        {
            Ok(c) => c,
            Err(e) => {
                log::error!("levx: cliente http (info): {e}");
                return;
            }
        };
        // da tempo do agente se apresentar ao painel e do computador ser cadastrado
        std::thread::sleep(Duration::from_secs(40));
        let mut prox_info = Instant::now();
        let mut prox_mini = Instant::now();
        loop {
            let (r, t) = (rid(), tok());
            if Instant::now() >= prox_info {
                let ok = enviar_info(&cli, painel, &r, &t);
                prox_info = Instant::now() + if ok { INTERVALO_INFO } else { REPETE_ERRO };
            }
            if Instant::now() >= prox_mini {
                let ok = enviar_miniatura(&cli, painel, &r, &t);
                prox_mini = Instant::now() + if ok { INTERVALO_MINI } else { REPETE_ERRO };
            }
            std::thread::sleep(Duration::from_secs(15));
        }
    });
    if let Err(e) = r {
        log::error!("levx: nao foi possivel iniciar a coleta de informacoes: {e}");
    }
}
