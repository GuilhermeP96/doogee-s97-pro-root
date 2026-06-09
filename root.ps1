<#
=====================================================================
 Doogee S97 Pro - Root autonomo via ADB/Fastboot + Magisk (WSL)
=====================================================================
 Fluxo testado e validado (caminho ADB/fastboot, NAO precisa de BROM):

   deps    - drivers MTK (.inf), platform-tools, WSL, extrai boot.img do
             firmware (baixa do MediaFire se faltar) e patcheia com Magisk
   unlock  - habilita/checa OEM unlock, vai pro fastboot e roda
             'fastboot flashing unlock'  (APAGA TODOS OS DADOS)
   flash   - grava a magisk_patched.img na particao boot e reinicia
   verify  - aguarda o boot e orienta instalar o Magisk.apk
   restore - regrava a boot.img de stock (recuperacao de bootloop)

 'all' encadeia deps -> unlock -> flash -> verify.

 Cada etapa tem TIMEOUT com sugestoes de retry/alternativa (driver,
 replug USB 2.0, combinacao de teclas, etc.), exatamente como foi
 necessario durante o processo real.

 Aparelho de referencia: Doogee S97 Pro (MT6785, Android 11, A/B,
 slot ativo 'a' -> particao 'boot').
=====================================================================
#>
[CmdletBinding()]
param(
    [ValidateSet('all','deps','unlock','flash','verify','restore','patch')]
    [string]$Phase = 'all',
    [string]$FirmwareZip = '',     # caminho do zip do firmware (auto-detecta/baixa se vazio)
    [switch]$SkipDrivers,          # nao reinstalar drivers MTK
    [switch]$AssumeYes             # nao pedir confirmacoes (wipe etc.)
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# ------------------------------------------------------------- caminhos
$root      = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$work      = Join-Path $root 'work'
$apk       = Join-Path $root 'Magisk.apk'
$ptDir     = Join-Path $root 'platform-tools'
$adb       = Join-Path $ptDir 'adb.exe'
$fastboot  = Join-Path $ptDir 'fastboot.exe'
$drvInf    = Join-Path $root 'drivers\android_winusb.inf'
$bootImg   = Join-Path $work 'boot.img'
$patched   = Join-Path $work 'magisk_patched.img'
$logFile   = Join-Path $work ('root_{0}.log' -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
$PART      = 'boot'   # A/B: 'boot' = slot ativo

# Fonte do firmware publicada pelo dono do aparelho (MediaFire) + nome do zip
$FW_NAME   = 'S7S88A7.DGE.DOOGEE_RU.HB.HJ.AZVFPEYDYT.20220114.V3.03.zip'
$FW_URL    = 'https://www.mediafire.com/file/hfunmjkf512sczx/S7S88A7.DGE.DOOGEE_RU.HB.HJ.AZVFPEYDYT.20220114.V3.03.zip/file'
$PT_URL    = 'https://dl.google.com/android/repository/platform-tools-latest-windows.zip'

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

function To-WslPath($p){
    $full = (Resolve-Path $p).Path
    '/mnt/' + $full.Substring(0,1).ToLower() + ($full.Substring(2) -replace '\\','/')
}

# Espera generica: roda $Test ate True ou estourar $TimeoutSec; mostra $OnTimeout (alternativas)
function Wait-For {
    param([scriptblock]$Test, [int]$TimeoutSec = 60, [int]$Poll = 3, [string]$What = 'condicao', [scriptblock]$OnTimeout)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $warned = $false
    while ($sw.Elapsed.TotalSeconds -lt $TimeoutSec) {
        if (& $Test) { return $true }
        # a ~60% do tempo, avisa que esta demorando e mostra alternativas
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

# Download direto do MediaFire (extrai o link real da pagina)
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

function Ensure-Firmware {
    # 1) parametro explicito  2) zip local  3) download MediaFire
    if ($FirmwareZip -and (Test-Path $FirmwareZip)) { return (Resolve-Path $FirmwareZip).Path }
    $local = Join-Path $root $FW_NAME
    if (Test-Path $local) { Ok "Firmware local encontrado: $FW_NAME"; return $local }
    $hit = Get-ChildItem $root -Filter '*.zip' | Where-Object { $_.Name -match 'DOOGEE' -and $_.Length -gt 1GB } | Select-Object -First 1
    if ($hit) { Ok "Firmware local encontrado: $($hit.Name)"; return $hit.FullName }
    Get-MediaFire -Url $FW_URL -OutFile $local
    if (-not (Test-Path $local)) { Die "Firmware nao disponivel." }
    return $local
}

function Extract-BootAndMagisk {
    param([string]$Fw)
    if (-not (Test-Path $work)) { New-Item -ItemType Directory -Path $work | Out-Null }
    if (-not (Test-Path $apk))  { Die "Magisk.apk ausente em $root." }
    Info "Extraindo boot.img do firmware e binarios do Magisk..."
    $ex = Join-Path $work '_extract.py'
    @"
import zipfile, os, sys
fw, apk, out = sys.argv[1], sys.argv[2], sys.argv[3]
zf = zipfile.ZipFile(fw)
boot = [n for n in zf.namelist() if n.lower().rstrip('/').endswith('boot.img') and 'debug' not in n.lower()]
if not boot: raise SystemExit('boot.img nao encontrado no firmware')
data = zf.read(boot[0]); open(os.path.join(out,'boot.img'),'wb').write(data)
assert data[:8] == b'ANDROID!', 'boot.img invalida (magic)'
print('  boot.img:', boot[0], len(data),'bytes')
z = zipfile.ZipFile(apk)
plan = {'lib/x86_64/libmagiskboot.so':'magiskboot','lib/arm64-v8a/libmagiskinit.so':'magiskinit',
        'lib/arm64-v8a/libmagisk.so':'magisk','lib/arm64-v8a/libinit-ld.so':'init-ld',
        'assets/stub.apk':'stub.apk','assets/boot_patch.sh':'boot_patch.sh','assets/util_functions.sh':'util_functions.sh'}
for s,d in plan.items(): open(os.path.join(out,d),'wb').write(z.read(s))
print('  Magisk', z.read('assets/util_functions.sh').decode().split("MAGISK_VER='")[1].split("'")[0])
"@ | Set-Content -Path $ex -Encoding UTF8
    Py $ex $Fw $apk $work 2>&1 | Tee-Object -FilePath $logFile -Append
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $bootImg)) { Die "Falha ao extrair boot.img/binarios." }

    # wrapper de patch p/ WSL (replica boot_patch.sh oficial; LF endings)
    $wsl = @'
#!/usr/bin/env bash
# Sem 'set -e': boot_patch.sh trata erros via abort e usa exit codes do magiskboot.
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
    Ensure-Wsl
    $wslWork = To-WslPath $work
    Info "Patcheando boot.img com Magisk via WSL..."
    & wsl.exe -e bash -lc "cd '$wslWork' && bash ./wsl_patch.sh" 2>&1 | Tee-Object -FilePath $logFile -Append
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $patched)) { Die "Patch falhou. Veja $logFile" }
    Ok ("magisk_patched.img gerado ({0:n2} MB)." -f ((Get-Item $patched).Length/1MB))
}

function Do-Deps {
    Step "Fase deps - dependencias, firmware e patch"
    if (-not (Test-Path $work)) { New-Item -ItemType Directory -Path $work | Out-Null }
    Ensure-PlatformTools
    Install-Drivers
    Ensure-Wsl
    $fw = Ensure-Firmware
    Extract-BootAndMagisk -Fw $fw
    Invoke-Patch
    Ok "Tudo pronto. magisk_patched.img em $work"
}

# --------------------------------------------------------------- UNLOCK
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
    Step "Fase unlock - desbloquear bootloader (APAGA TODOS OS DADOS)"

    if (-not $AssumeYes) {
        Warn "Esta etapa roda 'fastboot flashing unlock' e APAGA TUDO no aparelho."
        $r = Read-Host "    Digite 'UNLOCK' para confirmar"
        if ($r -ne 'UNLOCK') { Die "Unlock nao confirmado. Abortando." }
    }

    # Ja desbloqueado?
    if (Test-Fastboot) {
        $u = (Fastboot getvar unlocked) -join ' '
        if ($u -match 'unlocked:\s*yes') { Ok "Bootloader ja esta desbloqueado."; return }
    }

    # Precisamos do ADB pra checar OEM unlock + reiniciar no bootloader
    if (-not (Test-Fastboot)) {
        Step "Aguardando o aparelho no Android (ADB)"
        if (-not (Wait-Adb -Timeout 120)) { Die "Aparelho nao apareceu no ADB. Ligue no Android com Depuracao USB e tente de novo." }

        # OEM unlock habilitado?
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
    Ok "Bootloader DESBLOQUEADO (o aparelho fara wipe no proximo boot do Android)."
}

# --------------------------------------------------------------- FLASH
function Do-Flash {
    Step "Fase flash - gravar magisk_patched.img na particao boot"
    if (-not (Test-Path $patched)) { Die "magisk_patched.img ausente. Rode 'root.cmd deps' antes." }

    if (-not (Test-Fastboot)) {
        Step "Aguardando o modo fastboot"
        Hint "Se estiver no Android: 'adb reboot bootloader'. Se estiver no fastboot mas o PC nao ve: replug USB 2.0."
        if ((Get-AdbState) -eq 'device') { Adb reboot bootloader | Out-Null }
        if (-not (Wait-Fastboot -Timeout 120)) { Die "Fastboot nao detectado. Veja as dicas acima." }
    }

    # Confirma unlock antes de gravar
    if ((((Fastboot getvar unlocked) -join ' ') -notmatch 'unlocked:\s*yes')) {
        Die "Bootloader bloqueado. Rode 'root.cmd unlock' primeiro."
    }

    Step "Gravando boot <- magisk_patched.img"
    $out = Fastboot flash $PART $patched
    Add-Content $logFile ($out -join "`n")
    if (($out -join ' ') -notmatch 'OKAY|Finished') { Die "Falha ao gravar boot. Saida: $($out -join ' ')" }
    Ok "boot patchada gravada."

    Step "Reiniciando"
    Fastboot reboot | Out-Null
    Ok "Reiniciado. 1o boot faz wipe de fabrica (pode levar 3-5 min) e sobe com Magisk."
    Warn "NAO use 'fastboot boot' nesse aparelho: o MTK aceita o download mas NAO da boot pela RAM."
}

# --------------------------------------------------------------- VERIFY
function Do-Verify {
    Step "Fase verify - aguardando o aparelho subir"
    $okBoot = Wait-For -What "o boot do Android (wipe + 1o boot)" -TimeoutSec 360 -Poll 10 -Test {
        (Get-AdbState) -ne 'none'
    } -OnTimeout {
        Hint "Aviso 'Orange State' por ~5s e tela de formatacao sao normais no 1o boot."
        Hint "Se travar no logo ou ficar em loop: bootloop -> rode 'root.cmd restore' p/ voltar a boot stock."
    }
    if ($okBoot -and (Get-AdbState) -ne 'none') { Ok "Aparelho de volta (ADB visivel)." }
    else { Warn "Nao detectei o aparelho via ADB - apos o setup, ligue Depuracao USB para finalizar." }

    Step "Finalizar root (Magisk)"
    Info "1) Conclua o assistente de configuracao no celular."
    Info "2) Ligue Depuracao USB e instale o app:  platform-tools\adb install Magisk.apk"
    Info "3) Abra o Magisk; se pedir 'Additional Setup', aceite (ele reinicia uma vez)."
    if ((Get-AdbState) -eq 'device') {
        Pause-Enter "ENTER para instalar o Magisk.apk agora via adb (ou pule com -AssumeYes)"
        $o = Adb install -r $apk
        Add-Content $logFile ($o -join "`n")
        if (($o -join ' ') -match 'Success') { Ok "Magisk.apk instalado." } else { Warn "Instale manualmente: adb install Magisk.apk" }
    }
}

# --------------------------------------------------------------- RESTORE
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
    "Log iniciado $(Get-Date) | Phase=$Phase" | Set-Content $logFile
    Write-Host "=== Doogee S97 Pro Root (ADB/Fastboot) | fase: $Phase ===" -ForegroundColor White

    if ($Phase -ne 'patch') { Ensure-PlatformTools }

    switch ($Phase) {
        'deps'    { Do-Deps }
        'unlock'  { Do-Unlock }
        'flash'   { Do-Flash }
        'verify'  { Do-Verify }
        'restore' { Do-Restore }
        'patch'   { $fw = Ensure-Firmware; Extract-BootAndMagisk -Fw $fw; Invoke-Patch }
        'all'     { Do-Deps; Do-Unlock; Do-Flash; Do-Verify }
    }
    Write-Host "`n=== Concluido (fase: $Phase). Log: $logFile ===" -ForegroundColor Green
    exit 0
}
catch {
    Write-Host "`n=== ERRO: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "    Log: $logFile" -ForegroundColor Red
    exit 1
}
