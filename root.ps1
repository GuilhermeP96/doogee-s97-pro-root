<#
=====================================================================
 Doogee S97 Pro - Instalacao da Rom de fabrica + Root (Magisk)
=====================================================================
 Fluxo recomendado: 'factory' (BROM/Preloader via mtkclient)

   deps         - drivers MTK, platform-tools, WSL, valida/extrai o
                  firmware, instala deps do mtkclient e patcheia o
                  boot.img com Magisk (work\magisk_patched.img)
   factory      - INSTALA A ROM DO ZERO + ROOT em um passo via mtkclient
                  (BROM/Preloader): seccfg unlock -> wl <stage> ->
                  vbmeta disable -> reset. Stage tem boot_a = patched.
   factory-stock- Idem 'factory' porem sem root (boot stock).
   verify       - Aguarda o aparelho voltar e instala o Magisk.apk via adb.
   restore      - Caminho alternativo: regrava a boot stock via fastboot
                  (recuperacao rapida de bootloop, se o BL estiver unlocked).
   patch        - So (re)gera magisk_patched.img a partir do boot.img.

 Fluxo alternativo (fastboot, mantido para emergencias):
   unlock       - fastboot flashing unlock  (precisa do BL ja unlockable)
   flash        - fastboot flash boot magisk_patched.img

 'all' encadeia: deps -> factory -> verify.

 Cada espera tem TIMEOUT com sugestoes de retry (driver, replug USB 2.0,
 combinacao de teclas para BROM/fastboot).

 Aparelho de referencia: Doogee S97 Pro (MT6785, Android 11, A/B,
 slot ativo 'a' -> particoes *_a).
=====================================================================
#>
[CmdletBinding()]
param(
    [ValidateSet('all','deps','factory','factory-stock','verify','restore','patch','unlock','flash')]
    [string]$Phase = 'all',
    [string]$FirmwareZip = '',     # caminho do zip do firmware (auto-detecta/baixa se vazio)
    [string]$FirmwareDir = '',     # caminho da pasta ja extraida do firmware (override)
    [switch]$SkipDrivers,          # nao reinstalar drivers MTK
    [switch]$AssumeYes,            # nao pedir confirmacoes (wipe etc.)
    [switch]$IncludePreloader,     # tambem grava preloader (opt-in - risco de brick)
    [switch]$Force                 # ignora idempotencia: refaz patch, staging, etc.
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# ------------------------------------------------------------- caminhos
$root      = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$work      = Join-Path $root 'work'
$stage     = Join-Path $work 'factory_stage'
$apk       = Join-Path $root 'Magisk.apk'
$ptDir     = Join-Path $root 'platform-tools'
$adb       = Join-Path $ptDir 'adb.exe'
$fastboot  = Join-Path $ptDir 'fastboot.exe'
$drvInf    = Join-Path $root 'drivers\android_winusb.inf'
$bootImg   = Join-Path $work 'boot.img'
$patched   = Join-Path $work 'magisk_patched.img'
$logFile   = Join-Path $work ('root_{0}.log' -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
$PART      = 'boot'   # A/B: 'boot' = slot ativo (fastboot resolve _a)

# mtkclient (venv local ao projeto para manter a instalacao portavel)
$mtkVenv   = Join-Path $root '.venv'
$mtkPy     = Join-Path $mtkVenv 'Scripts\python.exe'
$mtkDir    = Join-Path $root 'mtkclient'
$mtkMain   = Join-Path $mtkDir 'mtk.py'
$mtkReqs   = Join-Path $mtkDir 'requirements.txt'

# Firmware
$FW_NAME   = 'S7S88A7.DGE.DOOGEE_RU.HB.HJ.AZVFPEYDYT.20220114.V3.03.zip'
$FW_DIRNM  = 'S7S88A7.DGE.DOOGEE_RU.HB.HJ.AZVFPEYDYT.20220114.V3.03'
$FW_URL    = 'https://www.mediafire.com/file/hfunmjkf512sczx/S7S88A7.DGE.DOOGEE_RU.HB.HJ.AZVFPEYDYT.20220114.V3.03.zip/file'
$PT_URL    = 'https://dl.google.com/android/repository/platform-tools-latest-windows.zip'

# Mapa Particao A/B (slot a) -> arquivo na pasta do firmware.
# Reflete o scatter (is_download: true) do MT6785 da v3.03.
# A staging recria <basename_da_particao>.bin para o 'mtk wl' casar o nome.
$script:FACTORY_MAP = [ordered]@{
    'vbmeta_a'         = 'vbmeta.img'
    'vbmeta_system_a'  = 'vbmeta_system.img'
    'vbmeta_vendor_a'  = 'vbmeta_vendor.img'
    'md1img_a'         = 'md1img-verified.img'
    'spmfw_a'          = 'spmfw-verified.img'
    'scp_a'            = 'scp-verified.img'
    'sspm_a'           = 'sspm-verified.img'
    'cam_vpu1_a'       = 'cam_vpu1-verified.img'
    'cam_vpu2_a'       = 'cam_vpu2-verified.img'
    'cam_vpu3_a'       = 'cam_vpu3-verified.img'
    'gz_a'             = 'gz-verified.img'
    'lk_a'             = 'lk-verified.img'
    'boot_a'           = 'boot.img'              # SUBSTITUIDO por magisk_patched.img na fase 'factory'
    'dtbo_a'           = 'dtbo-verified.img'
    'tee_a'            = 'tee-verified.img'
    'logo'             = 'logo-verified.bin'
    'super'            = 'super.img'             # ~3.7 GB
    'userdata'         = 'userdata.img'
}
$script:PRELOADER_SRC = 'preloader_k85v1_64.bin'  # opt-in via -IncludePreloader
# Path completo do preloader (setado por Ensure-FirmwareFolder).
# mtkclient precisa dele em --preloader para inicializar DRAM em UFS Samsung
# (sem o preloader, fica em loop "Emi data NOT accepted").
$script:preloaderPath = ''

# --------------------------------------------------------------- utils
function Step($m){ Write-Host "`n==> $m" -ForegroundColor Cyan;  Add-Content $logFile "==> $m" }
function Info($m){ Write-Host "    $m" -ForegroundColor Gray;     Add-Content $logFile "    $m" }
function Ok  ($m){ Write-Host "[OK] $m"  -ForegroundColor Green;  Add-Content $logFile "[OK] $m" }
function Warn($m){ Write-Host "[!]  $m"  -ForegroundColor Yellow; Add-Content $logFile "[!] $m" }
function Die ($m){ Write-Host "[X]  $m"  -ForegroundColor Red;    Add-Content $logFile "[X] $m"; throw $m }
function Hint($m){ Write-Host "     -> $m" -ForegroundColor DarkYellow; Add-Content $logFile "     -> $m" }

function Pause-Enter($m){ if (-not $AssumeYes) { Read-Host "    $m" | Out-Null } else { Info $m } }

function Resolve-Python {
    foreach ($c in @(@{exe='python';pre=@()}, @{exe='py';pre=@('-3.11')}, @{exe='py';pre=@('-3')})) {
        try {
            $v = & $c.exe @($c.pre) --version 2>&1
            if ($LASTEXITCODE -eq 0 -and "$v" -match 'Python 3') { return $c }
        } catch {}
    }
    Die "Python 3 nao encontrado no PATH (necessario p/ extrair o firmware/apk)."
}
$script:py = $null
function Py { param([Parameter(ValueFromRemainingArguments)]$a)
    if (-not $script:py) { $script:py = Resolve-Python }
    & $script:py.exe @($script:py.pre) @a
}

function Adb      { param([Parameter(ValueFromRemainingArguments)]$a) & $adb @a 2>&1 }
function Fastboot { param([Parameter(ValueFromRemainingArguments)]$a) & $fastboot @a 2>&1 }

# mtkclient sempre vai pelo venv compartilhado. Cwd = pasta do mtkclient.
# Roda com ErrorActionPreference=Continue pra nao quebrar com NativeCommandError
# (mtkclient escreve muito em stderr informativo).
# IMPORTANTE: streama cada linha para o console + log assim que aparece;
# operacoes longas (seccfg unlock, wl super.img) podem rodar 30s-30min sem
# output se ficar buferizando.
function Mtk {
    param([Parameter(ValueFromRemainingArguments)]$a)
    if (-not (Test-Path $mtkPy))   { Die "Python do venv compartilhado nao encontrado em $mtkPy. Rode 'root.cmd deps' antes." }
    if (-not (Test-Path $mtkMain)) { Die "mtkclient nao encontrado em $mtkDir." }
    Push-Location $mtkDir
    $old = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $mtkPy '-u' $mtkMain @a 2>&1 | ForEach-Object {
            $line = if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.Exception.Message } else { "$_" }
            Write-Host "    $line" -ForegroundColor DarkGray
            Add-Content -LiteralPath $logFile -Value $line
            $line   # emite para coleta no caller (Invoke-Mtk usa pra heuristica de erro)
        }
    }
    finally {
        $ErrorActionPreference = $old
        Pop-Location
    }
}

function To-WslPath($p){
    $full = (Resolve-Path $p).Path
    '/mnt/' + $full.Substring(0,1).ToLower() + ($full.Substring(2) -replace '\\','/')
}

function Wait-For {
    param([scriptblock]$Test, [int]$TimeoutSec = 60, [int]$Poll = 3, [string]$What = 'condicao', [scriptblock]$OnTimeout)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $warned = $false
    while ($sw.Elapsed.TotalSeconds -lt $TimeoutSec) {
        if (& $Test) { return $true }
        if (-not $warned -and $sw.Elapsed.TotalSeconds -gt ($TimeoutSec * 0.6)) {
            $warned = $true
            Warn "Aguardando $What ja faz $([int]$sw.Elapsed.TotalSeconds)s (esperado < ${TimeoutSec}s)..."
            if ($OnTimeout) { & $OnTimeout }
        }
        Start-Sleep -Seconds $Poll
    }
    return $false
}

function Get-AdbState {
    $out = & $adb devices 2>&1 | Where-Object { $_ -match "`t" }
    if ($out -match 'device$')       { return 'device' }
    if ($out -match 'unauthorized$') { return 'unauthorized' }
    if ($out -match 'recovery$')     { return 'recovery' }
    return 'none'
}
function Test-Fastboot { ((& $fastboot devices 2>&1) | Where-Object { $_ -match 'fastboot' }).Count -gt 0 }

# BROM: VID 0E8D / PID 0003.  Preloader: 0E8D / 2000.
function Test-Brom {
    $dev = Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue |
           Where-Object { $_.InstanceId -match 'USB\\VID_0E8D&PID_(0003|2000)' }
    return ($null -ne $dev)
}

# --------------------------------------------------------------- STATE DETECTION
# Modo atual do aparelho. Usado para pular passos ja feitos e rotear o fluxo.
function Get-DeviceMode {
    if (Test-Brom)     { return 'brom' }
    if (Test-Fastboot) { return 'fastboot' }
    $a = Get-AdbState
    if ($a -ne 'none') { return ("adb-" + $a) }
    return 'absent'
}

# magisk_patched.img esta atualizado em relacao a boot.img + Magisk.apk?
function Test-PatchedFresh {
    if ($Force) { return $false }
    if (-not (Test-Path $patched)) { return $false }
    $pTime = (Get-Item $patched).LastWriteTime
    foreach ($src in @($bootImg, $apk)) {
        if (-not (Test-Path $src)) { continue }
        if ((Get-Item $src).LastWriteTime -gt $pTime) { return $false }
    }
    # sanity: ANDROID! magic
    try { $head = [IO.File]::ReadAllBytes($patched)[0..7]; return ([Text.Encoding]::ASCII.GetString($head) -eq 'ANDROID!') }
    catch { return $false }
}

# Stage tem todos os arquivos esperados e boot_a.bin nao esta velho?
function Test-StageFresh {
    if ($Force) { return $false }
    if (-not (Test-Path $stage)) { return $false }
    if (-not (Test-Path $patched)) { return $false }
    $expected = $script:FACTORY_MAP.Keys.Count
    $count = (Get-ChildItem $stage -File -ErrorAction SilentlyContinue).Count
    if ($count -lt $expected) { return $false }
    $stagedBoot = Join-Path $stage 'boot_a.bin'
    if (-not (Test-Path $stagedBoot)) { return $false }
    return ((Get-Item $patched).LastWriteTime -le (Get-Item $stagedBoot).LastWriteTime)
}

# Magisk app ja instalado no aparelho (so vale em ADB device).
function Test-MagiskInstalled {
    if ((Get-AdbState) -ne 'device') { return $false }
    $pkgs = (Adb shell pm list packages com.topjohnwu.magisk) -join ''
    return ($pkgs -match 'com\.topjohnwu\.magisk')
}

# Sumario do estado das varias etapas - mostra o que ja esta pronto e o que vai rodar.
function Show-State {
    Step "Estado atual"
    $mode = Get-DeviceMode
    Info "Aparelho:           $mode"
    Info "Magisk.apk:         $(if (Test-Path $apk)     { 'presente' } else { 'AUSENTE (precisa)' })"
    Info "boot.img (stock):   $(if (Test-Path $bootImg) { 'extraida' } else { 'pendente' })"
    if (Test-PatchedFresh) {
        Info ("magisk_patched.img: fresh ({0:n2} MB, {1})" -f ((Get-Item $patched).Length/1MB), (Get-Item $patched).LastWriteTime)
    } elseif (Test-Path $patched) {
        Info "magisk_patched.img: stale (sera regenerado)"
    } else {
        Info "magisk_patched.img: pendente"
    }
    if (Test-StageFresh) {
        $totMB = ((Get-ChildItem $stage -File | Measure-Object -Property Length -Sum).Sum/1MB)
        Info ("factory_stage:      pronto ({0} arquivos, {1:n0} MB)" -f (Get-ChildItem $stage -File).Count, $totMB)
    } else {
        Info "factory_stage:      pendente"
    }
    if ($script:preloaderPath -and (Test-Path $script:preloaderPath)) {
        Info "preloader (--preloader): $($script:preloaderPath)"
    } else {
        Warn "preloader (--preloader): NAO conhecido ainda (deps roda Ensure-FirmwareFolder antes)"
    }
    if ($mode -eq 'fastboot') {
        $u = (Fastboot getvar unlocked) -join ' '
        if ($u -match 'unlocked:\s*yes') { Info "Bootloader:         UNLOCKED (fastboot)" }
        else                              { Info "Bootloader:         LOCKED" }
    }
    if ($mode -like 'adb-*') {
        Info "Magisk app:         $(if (Test-MagiskInstalled) { 'instalado' } else { 'nao instalado' })"
    }
    if ($Force) { Warn "Modo -Force: passos serao refeitos mesmo se ja prontos." }
}

# --------------------------------------------------------------- DEPS
function Ensure-PlatformTools {
    if ((Test-Path $adb) -and (Test-Path $fastboot)) { Ok "platform-tools presente."; return }
    Info "Baixando platform-tools do Google..."
    $zip = Join-Path $root 'platform-tools.zip'
    Invoke-WebRequest -Uri $PT_URL -OutFile $zip
    Expand-Archive -Path $zip -DestinationPath $root -Force
    if (-not (Test-Path $fastboot)) { Die "Falha ao obter platform-tools." }
    Ok "platform-tools instalado."
}

function Install-Drivers {
    if ($SkipDrivers) { Info "Drivers: pulado (-SkipDrivers)."; return }
    if (-not (Test-Path $drvInf)) { Warn "drivers\android_winusb.inf ausente - pulando instalacao de driver."; return }
    Info "Instalando driver MTK ADB/Fastboot (android_winusb.inf) via pnputil..."
    $out = & pnputil.exe /add-driver "$drvInf" /install 2>&1 | Out-String
    Add-Content $logFile $out
    if ($out -match 'sucesso|success|adicionad|added|importad') { Ok "Driver MTK instalado/atualizado." }
    else { Warn "pnputil retornou sem confirmacao clara (pode ja estar instalado). Veja o log." }
}

function Ensure-Wsl {
    & wsl.exe -e true 2>$null
    if ($LASTEXITCODE -ne 0) {
        Die "WSL nao operacional. Rode 'wsl --install -d Debian', reinicie e tente de novo."
    }
    Ok "WSL operacional."
}

# Roda comando nativo isolando ErrorActionPreference=Stop (PS 5.1 wrappa
# stderr como NativeCommandError). Captura saida, retorna [PSCustomObject]
# com .ExitCode e .Output (combinado stdout+stderr).
function Invoke-Native {
    param([string]$Exe, [string[]]$NativeArgs, [string]$LogTag)
    $combined = @()
    $exit = 0
    $old = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $combined = & $Exe @NativeArgs 2>&1
        $exit = $LASTEXITCODE
    } catch {
        $combined += "[Invoke-Native catch] " + $_.Exception.Message
        $exit = if ($LASTEXITCODE -ne 0) { $LASTEXITCODE } else { 1 }
    } finally {
        $ErrorActionPreference = $old
    }
    if ($LogTag) {
        Add-Content $logFile "=== $LogTag (exit=$exit) ==="
        Add-Content $logFile ($combined -join "`n")
    }
    [pscustomobject]@{ ExitCode = $exit; Output = $combined }
}

function Ensure-Mtkclient {
    if (-not (Test-Path $mtkMain)) { Die "mtkclient ausente em $mtkDir. Faca 'git clone https://github.com/bkerler/mtkclient' nessa pasta." }
    if (-not (Test-Path $mtkPy)) {
        Warn "Venv compartilhado $mtkVenv nao existe."
        $base = Resolve-Python
        Info "Criando venv em $mtkVenv ..."
        $r = Invoke-Native -Exe $base.exe -NativeArgs (@($base.pre) + @('-m','venv',$mtkVenv)) -LogTag 'venv create'
        if ($r.ExitCode -ne 0 -or -not (Test-Path $mtkPy)) { Die "Falha ao criar venv em $mtkVenv." }
    }
    # Probe rapido das deps cruciais; se faltar, faz pip install -r requirements.txt
    $probe = Invoke-Native -Exe $mtkPy -NativeArgs @('-c','import Cryptodome, usb, capstone, unicorn, keystone') -LogTag 'probe deps'
    if ($probe.ExitCode -eq 0) { Ok "mtkclient deps presentes no venv compartilhado."; return }

    Info "Instalando deps do mtkclient no venv compartilhado (pode levar 1-2 min)..."
    $r1 = Invoke-Native -Exe $mtkPy -NativeArgs @('-m','pip','install','--upgrade','pip') -LogTag 'pip upgrade'
    if ($r1.ExitCode -ne 0) { Warn "pip upgrade falhou (exit $($r1.ExitCode)) - continuando." }
    $r2 = Invoke-Native -Exe $mtkPy -NativeArgs @('-m','pip','install','-r',$mtkReqs) -LogTag 'pip install -r requirements'
    if ($r2.ExitCode -ne 0) { Die "Falha ao instalar deps do mtkclient (exit $($r2.ExitCode)). Veja $logFile" }

    $verify = Invoke-Native -Exe $mtkPy -NativeArgs @('-c','import Cryptodome, usb, capstone, unicorn, keystone') -LogTag 'verify deps'
    if ($verify.ExitCode -ne 0) {
        $tail = ($verify.Output | Select-Object -Last 5) -join "`n"
        Die "Deps do mtkclient ainda faltando apos pip install. Ultimas linhas:`n$tail`nLog: $logFile"
    }
    Ok "mtkclient deps instaladas."
}

function Get-MediaFire {
    param([string]$Url, [string]$OutFile)
    Info "Resolvendo link direto do MediaFire..."
    $html = (Invoke-WebRequest -Uri $Url -UseBasicParsing).Content
    $direct = $null
    $m = [regex]::Match($html, 'href="(https?://download[^"]+)"')
    if ($m.Success) { $direct = $m.Groups[1].Value }
    if (-not $direct) {
        $s = [regex]::Match($html, 'data-scrambled-url="([^"]+)"')
        if ($s.Success) { $direct = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($s.Groups[1].Value)) }
    }
    if (-not $direct) { Die "Nao consegui extrair o link direto do MediaFire. Baixe o zip manualmente e passe -FirmwareZip <caminho>." }
    Info "Baixando firmware (~2.2 GB) - isso demora. Origem: $direct"
    $sw = [Diagnostics.Stopwatch]::StartNew()
    Invoke-WebRequest -Uri $direct -OutFile $OutFile
    Ok ("Firmware baixado em {0:n0}s." -f $sw.Elapsed.TotalSeconds)
}

# Resolve a PASTA do firmware (com os .img). Prioridade:
#   1) -FirmwareDir explicito
#   2) <root>\<FW_DIRNM>\ ja extraida
#   3) extrai do <root>\<FW_NAME>.zip (-FirmwareZip ou padrao)
#   4) baixa do MediaFire + extrai
function Ensure-FirmwareFolder {
    $resolvedDir = $null
    if ($FirmwareDir -and (Test-Path $FirmwareDir)) {
        Ok "Firmware folder (override): $FirmwareDir"
        $resolvedDir = (Resolve-Path $FirmwareDir).Path
    }
    $localDir = Join-Path $root $FW_DIRNM
    if (-not $resolvedDir -and (Test-Path (Join-Path $localDir 'boot.img'))) {
        Ok "Firmware folder existente: $localDir"
        $resolvedDir = $localDir
    }
    if ($resolvedDir) {
        $pre = Join-Path $resolvedDir $script:PRELOADER_SRC
        if (Test-Path $pre) { $script:preloaderPath = $pre } else { $script:preloaderPath = '' }
        return $resolvedDir
    }

    # precisamos do zip
    $zip = $FirmwareZip
    if (-not $zip -or -not (Test-Path $zip)) {
        $candidate = Join-Path $root $FW_NAME
        if (Test-Path $candidate) { $zip = $candidate }
    }
    if (-not $zip -or -not (Test-Path $zip)) {
        $hit = Get-ChildItem $root -Filter '*.zip' | Where-Object { $_.Name -match 'DOOGEE' -and $_.Length -gt 1GB } | Select-Object -First 1
        if ($hit) { $zip = $hit.FullName }
    }
    if (-not $zip -or -not (Test-Path $zip)) {
        $zip = Join-Path $root $FW_NAME
        Get-MediaFire -Url $FW_URL -OutFile $zip
    }

    Info "Extraindo firmware do zip para $localDir ..."
    $sw = [Diagnostics.Stopwatch]::StartNew()
    Expand-Archive -Path $zip -DestinationPath $root -Force
    if (-not (Test-Path (Join-Path $localDir 'boot.img'))) {
        # alguns zips colocam tudo na raiz - tenta achar a pasta
        $found = Get-ChildItem $root -Directory | Where-Object { Test-Path (Join-Path $_.FullName 'boot.img') } | Select-Object -First 1
        if ($found) { $localDir = $found.FullName }
        else { Die "Apos extrair, nao achei a pasta com boot.img. Use -FirmwareDir <pasta>." }
    }
    Ok ("Firmware extraido em {0:n0}s -> $localDir" -f $sw.Elapsed.TotalSeconds)
    $pre = Join-Path $localDir $script:PRELOADER_SRC
    if (Test-Path $pre) { $script:preloaderPath = $pre } else { $script:preloaderPath = '' }
    return $localDir
}

function Extract-BootAndMagisk {
    param([string]$FwDir)
    if (-not (Test-Path $work)) { New-Item -ItemType Directory -Path $work | Out-Null }
    if (-not (Test-Path $apk))  { Die "Magisk.apk ausente em $root." }

    $srcBoot = Join-Path $FwDir 'boot.img'
    if (-not (Test-Path $srcBoot)) { Die "boot.img ausente em $FwDir" }
    Copy-Item $srcBoot $bootImg -Force
    $magic = [IO.File]::ReadAllBytes($bootImg)[0..7]
    $magicStr = [Text.Encoding]::ASCII.GetString($magic)
    if ($magicStr -ne 'ANDROID!') { Die "boot.img invalida (magic '$magicStr' != 'ANDROID!')" }
    Info ("boot.img stock copiada para work\ ({0:n2} MB)" -f ((Get-Item $bootImg).Length/1MB))

    Info "Extraindo binarios do Magisk.apk..."
    $ex = Join-Path $work '_extract_apk.py'
    @"
import zipfile, os, sys
apk, out = sys.argv[1], sys.argv[2]
z = zipfile.ZipFile(apk)
plan = {'lib/x86_64/libmagiskboot.so':'magiskboot','lib/arm64-v8a/libmagiskinit.so':'magiskinit',
        'lib/arm64-v8a/libmagisk.so':'magisk','lib/arm64-v8a/libinit-ld.so':'init-ld',
        'assets/stub.apk':'stub.apk','assets/boot_patch.sh':'boot_patch.sh','assets/util_functions.sh':'util_functions.sh'}
for s,d in plan.items(): open(os.path.join(out,d),'wb').write(z.read(s))
print('  Magisk', z.read('assets/util_functions.sh').decode().split("MAGISK_VER='")[1].split("'")[0])
"@ | Set-Content -Path $ex -Encoding UTF8
    Py $ex $apk $work 2>&1 | Tee-Object -FilePath $logFile -Append
    if ($LASTEXITCODE -ne 0) { Die "Falha ao extrair binarios do Magisk." }

    $wsl = @'
#!/usr/bin/env bash
cd "$(cd "$(dirname "$0")" && pwd)"
[ -f boot.img ] || { echo "ERRO: boot.img ausente"; exit 1; }
export SOURCEDMODE=1 BOOTMODE=false
export KEEPVERITY=true KEEPFORCEENCRYPT=true PATCHVBMETAFLAG=false RECOVERYMODE=false LEGACYSAR=false
ui_print(){ echo "  $1"; }
abort(){ echo "PATCH FALHOU: $1" >&2; exit 1; }
grep_prop(){ :; }
chmod 755 magiskboot magiskinit magisk init-ld 2>/dev/null || true
rm -f new-boot.img magisk_patched.img
. ./boot_patch.sh boot.img
[ -f new-boot.img ] || abort "new-boot.img nao gerado"
mv -f new-boot.img magisk_patched.img
echo "OK: magisk_patched.img"
'@
    [IO.File]::WriteAllText((Join-Path $work 'wsl_patch.sh'), ($wsl -replace "`r`n","`n"), (New-Object Text.UTF8Encoding $false))
}

function Invoke-Patch {
    if (Test-PatchedFresh) {
        Ok ("magisk_patched.img ja fresh ({0:n2} MB, {1}) - pulando (use -Force para refazer)." -f ((Get-Item $patched).Length/1MB), (Get-Item $patched).LastWriteTime)
        return
    }
    Ensure-Wsl
    $wslWork = To-WslPath $work
    Info "Patcheando boot.img com Magisk via WSL..."
    $r = Invoke-Native -Exe 'wsl.exe' -NativeArgs @('-e','bash','-lc',"cd '$wslWork' && bash ./wsl_patch.sh") -LogTag 'wsl magisk patch'
    if ($r.ExitCode -ne 0 -or -not (Test-Path $patched)) {
        $tail = ($r.Output | Select-Object -Last 10) -join "`n"
        Die "Patch falhou (exit $($r.ExitCode)).`n$tail`nLog: $logFile"
    }
    Ok ("magisk_patched.img gerado ({0:n2} MB)." -f ((Get-Item $patched).Length/1MB))
}

function Do-Deps {
    Step "Fase deps - dependencias, firmware e patch do boot"
    if (-not (Test-Path $work)) { New-Item -ItemType Directory -Path $work | Out-Null }
    Ensure-PlatformTools
    Install-Drivers
    Ensure-Wsl
    Ensure-Mtkclient
    $fwDir = Ensure-FirmwareFolder
    Extract-BootAndMagisk -FwDir $fwDir
    Invoke-Patch
    Ok "Tudo pronto. magisk_patched.img em $work"
    return $fwDir
}

# --------------------------------------------------------------- STAGE (factory)
# Constroi work\factory_stage\ com hardlinks dos arquivos do firmware,
# renomeados para casar com os nomes de particao (mtk wl usa basename sem extensao).
# Para 'factory' (com root), boot_a.bin = magisk_patched.img.
function Stage-Factory {
    param([string]$FwDir, [switch]$Stock)

    # idempotente: se ja esta pronto (modo, contagem, freshness do boot_a) reusa
    if (-not $Stock -and (Test-StageFresh)) {
        $totMB = ((Get-ChildItem $stage -File | Measure-Object -Property Length -Sum).Sum/1MB)
        Ok ("Staging ja pronto ({0} arquivos, {1:n0} MB) - pulando (use -Force para refazer)." -f (Get-ChildItem $stage -File).Count, $totMB)
        return
    }
    if (Test-Path $stage) {
        Info "Limpando staging anterior: $stage"
        Remove-Item -Recurse -Force $stage
    }
    New-Item -ItemType Directory -Path $stage | Out-Null

    $missing = @()
    foreach ($k in $script:FACTORY_MAP.Keys) {
        $src = Join-Path $FwDir $script:FACTORY_MAP[$k]
        if (-not (Test-Path $src)) { $missing += "$k -> $($script:FACTORY_MAP[$k])" }
    }
    if ($missing.Count -gt 0) {
        Warn "Arquivos do firmware ausentes:"
        $missing | ForEach-Object { Hint $_ }
        Die "Firmware incompleto em $FwDir."
    }
    if ($IncludePreloader -and -not (Test-Path (Join-Path $FwDir $script:PRELOADER_SRC))) {
        Die "-IncludePreloader pediu, mas $script:PRELOADER_SRC ausente em $FwDir."
    }

    $totalBytes = 0
    foreach ($k in $script:FACTORY_MAP.Keys) {
        $srcName = $script:FACTORY_MAP[$k]
        $src     = Join-Path $FwDir $srcName
        $dst     = Join-Path $stage ($k + '.bin')

        # boot_a recebe o patched (rootado), a menos que -Stock
        if ($k -eq 'boot_a' -and -not $Stock) {
            if (-not (Test-Path $patched)) { Die "magisk_patched.img ausente. Rode 'root.cmd deps' antes." }
            Copy-Item $patched $dst -Force
            $totalBytes += (Get-Item $dst).Length
            Info ("staged boot_a.bin <- magisk_patched.img ({0:n2} MB) [ROOTADO]" -f ((Get-Item $dst).Length/1MB))
            continue
        }

        # hardlink NTFS (mesmo volume) - evita duplicar 3.7 GB do super.img.
        # mklink /H eh portatil entre PS 5.1 e 7+. Falha cai para Copy-Item.
        $mklOut = & cmd.exe /c "mklink /H `"$dst`" `"$src`" 2>&1"
        if ($LASTEXITCODE -eq 0 -and (Test-Path $dst)) {
            $totalBytes += (Get-Item $src).Length
            Info ("staged $($k).bin <- $srcName (hardlink, {0:n2} MB)" -f ((Get-Item $src).Length/1MB))
        } else {
            Warn "mklink /H falhou ($mklOut); usando copia."
            Copy-Item $src $dst -Force
            $totalBytes += (Get-Item $dst).Length
        }
    }

    if ($IncludePreloader) {
        $src = Join-Path $FwDir $script:PRELOADER_SRC
        $dst = Join-Path $stage 'preloader.bin'
        & cmd.exe /c "mklink /H `"$dst`" `"$src`" 2>&1" | Out-Null
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path $dst)) { Copy-Item $src $dst -Force }
        Warn "Preloader incluso no staging (-IncludePreloader). Risco de brick se a versao for incompativel."
    }

    $mode = if ($Stock) { 'STOCK' } else { 'ROOTADO (Magisk em boot_a)' }
    Ok ("Staging pronto ({0} arquivos, ~{1:n2} GB) - modo: $mode" -f (Get-ChildItem $stage).Count, ($totalBytes/1GB))
}

# --------------------------------------------------------------- FACTORY (mtkclient/BROM)
function Wait-Brom {
    param([int]$Timeout = 180)
    if (Test-Brom) {
        Ok "Aparelho ja esta em BROM/Preloader - pulando espera."
        return $true
    }
    Step "Aguardando aparelho em BROM/Preloader (USB 0E8D)"
    Hint "1) DESLIGUE o aparelho (segure Power ~15s)."
    Hint "2) Mantenha pressionados Volume+  E  Volume-  juntos."
    Hint "3) Conecte o cabo USB no PC sem soltar os botoes."
    Hint "4) Se nao detectar em 60s: tente outra porta USB 2.0 / outro cabo / reinstale o driver com 'root.cmd deps'."
    return (Wait-For -What "aparelho em BROM (PID 0003/2000)" -TimeoutSec $Timeout -Poll 2 -Test { Test-Brom } -OnTimeout {
        Hint "Sem deteccao? Algumas variantes precisam de adapter sem dados ou usar 'mtkclient stage' separado."
        Hint "Tambem voce pode usar a fase 'unlock' + 'flash' (caminho fastboot - precisa do BL unlockable)."
    })
}

# Re-entrada de BROM entre passos do mtkclient.
# Comportamento normal do MT6785: apos cada operacao DA que altera estado
# (seccfg unlock, wl, vbmeta), o aparelho auto-reseta. Mostra "carregando
# bateria" rapidinho e desliga. Precisa do tripe: desconecta -> segura
# Vol+ + Vol- -> reconecta -- para entrar em BROM de novo.
function Wait-BromBetweenSteps {
    param([string]$LastOp, [string]$NextOp, [int]$Timeout = 300)
    if (Test-Brom) {
        Info "Aparelho ainda em BROM - sem precisar reconectar."
        return $true
    }
    Step "Aparelho saiu do BROM apos '$LastOp' (esperado - auto-reset do MT6785)"
    Hint "1) Espere o aparelho desligar (~10s; ele mostra 'bateria carregando' rapidinho e desliga)."
    Hint "2) DESCONECTE o cabo USB."
    Hint "3) Segure Volume+  E  Volume-  juntos."
    Hint "4) RECONECTE o cabo USB sem soltar os botoes."
    Hint "5) Quando aparecer no PC, o script segue automaticamente para '$NextOp'."
    return (Wait-For -What "aparelho voltar ao BROM para '$NextOp'" -TimeoutSec $Timeout -Poll 2 -Test { Test-Brom } -OnTimeout {
        Hint "Sem deteccao apos $Timeout`s. Verifique cabo/porta e tente forcar BROM novamente."
    })
}

# Roda 'mtk <cmd>' e devolve sucesso/insucesso baseado em saida.
# Mtk ja loga linha-a-linha no arquivo, entao aqui so adicionamos cabecalho.
# Injeta automaticamente --preloader <path> quando conhecido: sem isso o mtk
# em aparelhos com UFS Samsung trava em "Emi data NOT accepted" (loop infinito
# tentando bater DRAM config com a base interna).
function Invoke-Mtk {
    param([string[]]$MtkArgs, [string]$What)
    Step "mtkclient: $What"
    $fullArgs = @()
    if ($script:preloaderPath -and (Test-Path $script:preloaderPath)) {
        $fullArgs += @('--preloader', $script:preloaderPath)
    } else {
        Warn "preloader path nao conhecido - mtk pode travar em DRAM init se for UFS."
    }
    $fullArgs += $MtkArgs
    Info "cmd: mtk.py $($fullArgs -join ' ')"
    Add-Content $logFile ("=== mtk " + ($fullArgs -join ' ') + " ===")
    $out = Mtk @fullArgs
    if ($LASTEXITCODE -ne 0) {
        Warn "mtk retornou exit code $LASTEXITCODE."
    }
    $joined = $out -join ' '
    # 'already unlocked' / 'already locked' = estado ja desejado, tratamos como sucesso
    if ($joined -match 'Device is already (unlocked|locked)') {
        Warn "mtkclient: $($matches[0]) - tratando como sucesso (idempotente)."
        Ok "$What concluido (estado ja era o desejado)."
        return $out
    }
    # heuristicas de erro real
    if ($joined -match 'Traceback|exception|FAILED|aborting|Error on running da') {
        Die "mtkclient reportou erro em '$What'. Veja $logFile"
    }
    Ok "$What concluido."
    return $out
}

function Do-Factory {
    param([switch]$Stock)
    $label = if ($Stock) { 'factory-stock (sem root)' } else { 'factory (rom + root)' }
    Step "Fase $label - flash completo via BROM (mtkclient)"

    # Resolver firmware e preloader path ANTES de mostrar Show-State,
    # para o sumario refletir o estado correto.
    Ensure-Mtkclient
    $fwDir = Ensure-FirmwareFolder   # idempotente; seta $script:preloaderPath
    Show-State

    if (-not $AssumeYes) {
        Warn "Esta etapa APAGA TUDO no aparelho (factory wipe)."
        Warn "Vai gravar: vbmeta/super/userdata/logo/boot_a/lk/tee/gz/cam_vpu*/scp/sspm/spmfw/md1img/dtbo."
        if ($IncludePreloader) { Warn "Tambem vai gravar PRELOADER - se travar, sem caminho de volta facil." }
        $r = Read-Host "    Digite 'FLASH' para confirmar"
        if ($r -ne 'FLASH') { Die "Flash nao confirmado. Abortando." }
    }

    if (-not $Stock) {
        if (-not (Test-Path $patched)) {
            Warn "magisk_patched.img ausente. Rodando patch agora..."
            if (-not (Test-Path $bootImg)) { Extract-BootAndMagisk -FwDir $fwDir }
            Invoke-Patch
        }
    }

    Stage-Factory -FwDir $fwDir -Stock:$Stock
    if (-not (Wait-Brom -Timeout 240)) { Die "Aparelho nao apareceu em BROM/Preloader. Veja as dicas acima e tente de novo." }
    Ok "Aparelho em BROM/Preloader detectado."

    # IMPORTANTE: o MT6785 com mtkclient auto-reseta entre operacoes DA.
    # Entre cada passo o usuario tem que re-entrar em BROM (desconecta,
    # Vol+ + Vol-, reconecta). 'Wait-BromBetweenSteps' detecta e espera.

    # 1) Unlock seccfg (BL unlock em nivel de firmware - antes do flash para o BL aceitar)
    Invoke-Mtk -MtkArgs @('da','seccfg','unlock') -What "seccfg unlock"
    if (-not (Wait-BromBetweenSteps -LastOp "seccfg unlock" -NextOp "wl (gravar particoes)" -Timeout 300)) {
        Die "Aparelho nao voltou ao BROM apos seccfg unlock."
    }

    # 2) Grava o staging inteiro via wl (mtkclient casa basename -> particao).
    # Esta eh a etapa LONGA (super.bin ~3.7 GB pode levar 10-30 min em USB 2.0).
    Invoke-Mtk -MtkArgs @('wl', $stage) -What "wl $stage"

    # 3) Disable verity/verification (necessario p/ Magisk root sobreviver)
    if (-not $Stock) {
        if (-not (Wait-BromBetweenSteps -LastOp "wl" -NextOp "vbmeta disable verity" -Timeout 300)) {
            Die "Aparelho nao voltou ao BROM apos wl."
        }
        Invoke-Mtk -MtkArgs @('da','vbmeta','3') -What "vbmeta disable verity/verification"
    }

    # 4) Reboot final
    if (-not (Wait-BromBetweenSteps -LastOp ($(if($Stock){'wl'}else{'vbmeta 3'})) -NextOp "reset final" -Timeout 300)) {
        Warn "Aparelho nao voltou ao BROM - mas como vamos so resetar, tudo bem. Pulando."
    } else {
        Step "Resetando aparelho"
        Add-Content $logFile "=== mtk reset ==="
        Mtk reset | Out-Null
        Ok "Reset enviado."
    }
    Ok "Factory + root concluido. Desconecte o cabo, segure Power ~3s para ligar."
    Warn "1o boot apos factory pode levar 3-7 min (formata userdata e configura)."
}

# --------------------------------------------------------------- VERIFY
function Do-Verify {
    Step "Fase verify - aguardando o aparelho subir"
    $okBoot = Wait-For -What "o boot do Android (wipe + 1o boot)" -TimeoutSec 480 -Poll 10 -Test {
        (Get-AdbState) -ne 'none'
    } -OnTimeout {
        Hint "Aviso 'Orange State' por ~5s e tela de formatacao sao normais no 1o boot."
        Hint "Se travar no logo ou ficar em loop: bootloop -> 'root.cmd restore' (fastboot) ou refaz 'root.cmd factory'."
    }
    if ($okBoot -and (Get-AdbState) -ne 'none') { Ok "Aparelho de volta (ADB visivel)." }
    else { Warn "Nao detectei o aparelho via ADB - apos o setup, ligue Depuracao USB para finalizar." }

    Step "Finalizar root (Magisk)"
    Info "1) Conclua o assistente de configuracao no celular."
    Info "2) Ligue Depuracao USB nas Opcoes do desenvolvedor."
    Info "3) Abra o app Magisk; se pedir 'Additional Setup', aceite (ele reinicia uma vez)."
    if ((Get-AdbState) -ne 'device') {
        Warn "ADB nao disponivel - instale o Magisk.apk manualmente apos completar o setup."
        return
    }
    if (Test-MagiskInstalled) {
        Ok "Magisk.apk ja instalado no aparelho - pulando 'adb install'."
        return
    }
    Pause-Enter "ENTER para instalar o Magisk.apk agora via adb (ou pule com -AssumeYes)"
    $o = Adb install -r $apk
    Add-Content $logFile ($o -join "`n")
    if (($o -join ' ') -match 'Success') { Ok "Magisk.apk instalado." } else { Warn "Instale manualmente: adb install Magisk.apk" }
}

# --------------------------------------------------------------- LEGADO FASTBOOT (alternativa)
function Wait-Adb {
    param([int]$Timeout = 120)
    Wait-For -What "o aparelho no ADB (Android, depuracao USB ON)" -TimeoutSec $Timeout -Test { (Get-AdbState) -eq 'device' } -OnTimeout {
        $st = Get-AdbState
        if ($st -eq 'unauthorized') { Hint "Aparelho 'unauthorized': aceite a janela 'Permitir depuracao USB' na tela do celular." }
        else {
            Hint "Conecte o cabo, ligue o aparelho no Android e habilite Depuracao USB (Opcoes do desenvolvedor)."
            Hint "Driver: rode 'root.cmd deps' p/ reinstalar, ou troque pra porta USB 2.0 / outro cabo."
        }
    }
}

function Wait-Fastboot {
    param([int]$Timeout = 90)
    Wait-For -What "o modo fastboot no PC" -TimeoutSec $Timeout -Test { Test-Fastboot } -OnTimeout {
        Hint "Se a tela ja mostra o fastboot mas o PC nao ve: DESCONECTE e RECONECTE o cabo USB."
        Hint "Prefira uma porta USB 2.0 (as azuis 3.0 costumam falhar com fastboot MTK). Troque o cabo se persistir."
        Hint "Driver: 'root.cmd deps' reinstala o android_winusb.inf."
        Hint "Sem fastboot na tela? Desligue (Power ~15s) e segure Power + Volume CIMA p/ entrar."
    }
}

function Do-Unlock {
    Step "Fase unlock - desbloquear bootloader via fastboot (APAGA TODOS OS DADOS)"
    Warn "Esta fase eh do caminho ALTERNATIVO (fastboot). 'factory' ja desbloqueia via BROM."

    if (-not $AssumeYes) {
        $r = Read-Host "    Digite 'UNLOCK' para confirmar"
        if ($r -ne 'UNLOCK') { Die "Unlock nao confirmado. Abortando." }
    }

    if (Test-Fastboot) {
        $u = (Fastboot getvar unlocked) -join ' '
        if ($u -match 'unlocked:\s*yes') { Ok "Bootloader ja esta desbloqueado."; return }
    }

    if (-not (Test-Fastboot)) {
        Step "Aguardando o aparelho no Android (ADB)"
        if (-not (Wait-Adb -Timeout 120)) { Die "Aparelho nao apareceu no ADB. Ligue no Android com Depuracao USB e tente de novo." }

        $oem = (Adb shell getprop sys.oem_unlock_allowed) -join ''
        if ($oem.Trim() -ne '1') {
            Warn "'Desbloqueio de OEM' esta DESLIGADO no aparelho."
            Hint "Ajustes > Sobre > toque 7x em 'Numero da versao'."
            Hint "Ajustes > Sistema > Opcoes do desenvolvedor > ligue 'Desbloqueio de OEM' (e 'Depuracao USB')."
            if (-not (Wait-For -What "voce ligar o Desbloqueio de OEM" -TimeoutSec 180 -Poll 5 -Test {
                        ((Adb shell getprop sys.oem_unlock_allowed) -join '').Trim() -eq '1' })) {
                Die "OEM unlock continua desligado. Ligue e rode 'root.cmd unlock' de novo."
            }
        }
        Ok "OEM unlock habilitado."

        Step "Reiniciando no bootloader (fastboot)"
        Adb reboot bootloader | Out-Null
        if (-not (Wait-Fastboot -Timeout 90)) { Die "Fastboot nao detectado apos reiniciar." }
    }
    Ok "Em fastboot."

    Step "Enviando 'fastboot flashing unlock' - CONFIRME NA TELA DO CELULAR"
    Hint "Na tela: use Volume p/ escolher 'Yes/Unlock' e Power p/ confirmar (a janela dura ~30s)."
    $out = Fastboot flashing unlock
    Add-Content $logFile ($out -join "`n")

    if (-not (Wait-For -What "confirmacao do unlock na tela" -TimeoutSec 60 -Poll 4 -Test {
                (Test-Fastboot) -and (((Fastboot getvar unlocked) -join ' ') -match 'unlocked:\s*yes') })) {
        Warn "Nao confirmei 'unlocked: yes'. Se voce confirmou na tela, o aparelho pode ter reiniciado."
        Hint "Reentre no fastboot e rode 'root.cmd flash' (o estado sera reavaliado)."
        Die "Unlock nao confirmado automaticamente."
    }
    Ok "Bootloader DESBLOQUEADO."
}

function Do-Flash {
    Step "Fase flash (fastboot) - gravar magisk_patched.img na particao boot"
    if (-not (Test-Path $patched)) { Die "magisk_patched.img ausente. Rode 'root.cmd deps' antes." }

    if (-not (Test-Fastboot)) {
        if ((Get-AdbState) -eq 'device') { Adb reboot bootloader | Out-Null }
        if (-not (Wait-Fastboot -Timeout 120)) { Die "Fastboot nao detectado. Veja as dicas acima." }
    }

    if ((((Fastboot getvar unlocked) -join ' ') -notmatch 'unlocked:\s*yes')) {
        Die "Bootloader bloqueado. Rode 'root.cmd unlock' primeiro (ou faca 'factory' que destrava via BROM)."
    }

    Step "Gravando boot <- magisk_patched.img"
    $out = Fastboot flash $PART $patched
    Add-Content $logFile ($out -join "`n")
    if (($out -join ' ') -notmatch 'OKAY|Finished') { Die "Falha ao gravar boot. Saida: $($out -join ' ')" }
    Ok "boot patchada gravada."

    Step "Reiniciando"
    Fastboot reboot | Out-Null
    Ok "Reiniciado. 1o boot faz wipe de fabrica (3-5 min)."
}

function Do-Restore {
    Step "Fase restore - regravar boot.img de stock (recuperacao)"
    if (-not (Test-Path $bootImg)) { Die "boot.img de stock ausente. Rode 'root.cmd deps' p/ reextrair do firmware." }
    if (-not (Test-Fastboot)) {
        if ((Get-AdbState) -eq 'device') { Adb reboot bootloader | Out-Null }
        if (-not (Wait-Fastboot -Timeout 120)) { Die "Fastboot nao detectado." }
    }
    Step "Gravando boot <- boot.img (stock)"
    $out = Fastboot flash $PART $bootImg
    Add-Content $logFile ($out -join "`n")
    if (($out -join ' ') -notmatch 'OKAY|Finished') { Die "Falha ao restaurar. Saida: $($out -join ' ')" }
    Fastboot reboot | Out-Null
    Ok "boot stock restaurada e reiniciando."
}

# --------------------------------------------------------------- main
try {
    if (-not (Test-Path $work)) { New-Item -ItemType Directory -Path $work | Out-Null }
    "Log iniciado $(Get-Date) | Phase=$Phase | IncludePreloader=$IncludePreloader" | Set-Content $logFile
    Write-Host "=== Doogee S97 Pro Root (ADB/Fastboot + mtkclient) | fase: $Phase ===" -ForegroundColor White

    if ($Phase -ne 'patch') { Ensure-PlatformTools }   # idempotente; util pra fase verify pos-factory

    switch ($Phase) {
        'deps'          { Do-Deps | Out-Null }
        'patch'         { $fw = Ensure-FirmwareFolder; Extract-BootAndMagisk -FwDir $fw; Invoke-Patch }
        'factory'       { Do-Factory }
        'factory-stock' { Do-Factory -Stock }
        'verify'        { Do-Verify }
        'restore'       { Do-Restore }
        'unlock'        { Do-Unlock }
        'flash'         { Do-Flash }
        'all'           { Do-Deps | Out-Null; Do-Factory; Do-Verify }
    }
    Write-Host "`n=== Concluido (fase: $Phase). Log: $logFile ===" -ForegroundColor Green
    exit 0
}
catch {
    Write-Host "`n=== ERRO: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "    Log: $logFile" -ForegroundColor Red
    exit 1
}
