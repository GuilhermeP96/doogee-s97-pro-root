# Doogee S97 Pro — Rom de fábrica + Root (mtkclient/BROM + Magisk)

Scripts para **instalar a ROM oficial do zero e deixar o aparelho rooteado em
um único passo** no **Doogee S97 Pro** (MediaTek MT6785, Android 11, A/B),
no Windows.

Caminho padrão: **BootROM/Preloader via mtkclient**.

  1. Patcheia a `boot.img` oficial com o **Magisk** (`boot_patch.sh` no **WSL**).
  2. Coloca o aparelho em **BROM** (Vol+ + Vol- + USB com aparelho desligado).
  3. Roda `mtk da seccfg unlock` (destrava o bootloader em nível de firmware).
  4. Grava todas as partições do firmware oficial via `mtk wl <staging>` —
     `boot_a` recebe a versão patcheada (rootada), o resto vem do stock.
  5. Roda `mtk da vbmeta 3` (desliga verity/verification para o Magisk
     sobreviver) e dá `mtk reset`.

Resultado: ROM zerada de fábrica + Magisk root + bootloader unlocked, sem
precisar confirmar `fastboot flashing unlock` na tela.

> Caminho **alternativo** (mantido): `fastboot flashing unlock` + `fastboot
> flash boot magisk_patched.img`. Útil se o aparelho já está em estado bom e
> você só quer rootear sem reinstalar a ROM — fases `unlock` + `flash`.

> ⚠️ **APAGA TODOS OS DADOS.** Tanto o factory flash quanto o unlock fazem
> wipe completo. Faça backup antes.

> ⚠️ Use por sua conta e risco. Rootear / destravar o BL afeta garantia,
> banking apps e OTAs. Foi testado **somente no Doogee S97 Pro EEA**;
> a `boot.img` e o firmware são específicos do modelo — não use em outro
> aparelho.

---

## Pré-requisitos

- Windows 10/11 (testado no 11) com **PowerShell** e permissão de administrador.
- **WSL** com uma distro (ex.: Debian): `wsl --install -d Debian`.
- **Python 3** no PATH (cria um venv local em `.venv` para o
  mtkclient e para extrair zip/apk).
- Cabo USB **com dados** (de preferência porta USB 2.0).

O resto (platform-tools, driver MTK, firmware, mtkclient, deps Python) o
script baixa/instala sozinho.

---

## Uso rápido (factory + root)

1. Dê duplo-clique em **`root.cmd`** (ele pede admin) — ou no terminal:

   ```bat
   root.cmd            :: faz tudo: deps -> factory -> verify
   ```

2. A fase **deps** prepara: drivers, platform-tools, WSL, mtkclient, firmware,
   e patcheia a `boot.img` com Magisk gerando `work\magisk_patched.img`.

3. A fase **factory** te orienta a colocar o aparelho em **BROM**:

   - **Desligue** o aparelho (segure Power ~15s).
   - Mantenha **Volume+ e Volume- pressionados juntos**.
   - **Conecte o cabo USB** sem soltar os botões.
   - O script detecta o dispositivo BROM (`USB\VID_0E8D&PID_0003`) e roda
     `seccfg unlock` → `wl <staging>` → `vbmeta 3` → `reset`.

4. Ao reiniciar, o **primeiro boot demora 3–7 min** (formata `userdata` e
   inicializa). A fase **verify** espera o ADB voltar e instala o `Magisk.apk`.

### Fases isoladas

```bat
root.cmd deps           :: drivers + platform-tools + WSL + mtkclient deps + firmware + patch
root.cmd factory        :: BROM -> seccfg unlock -> wl(staging com boot patched) -> vbmeta 3 -> reset
root.cmd factory-stock  :: igual ao factory porem com boot.img stock (sem root)
root.cmd verify         :: aguarda Android subir e instala o Magisk.apk
root.cmd patch          :: so (re)gera magisk_patched.img a partir do firmware
root.cmd restore        :: regrava boot.img stock via fastboot (recuperacao rapida)
root.cmd unlock         :: caminho alternativo: fastboot flashing unlock
root.cmd flash          :: caminho alternativo: fastboot flash boot magisk_patched.img
```

Opções (passe depois da fase):
`-SkipDrivers`, `-AssumeYes`, `-IncludePreloader`, `-Force`,
`-FirmwareZip "C:\caminho\firmware.zip"`,
`-FirmwareDir "C:\caminho\pasta_extraida"`.

### Idempotência (passos já feitos são pulados)

Toda execução começa com um **sumário do estado atual** (`Show-State`):

```
==> Estado atual
    Aparelho:           brom        (brom / fastboot / adb-device / adb-unauthorized / absent)
    Magisk.apk:         presente
    boot.img (stock):   extraida
    magisk_patched.img: fresh (32,00 MB, 11/06/2026 15:06:35)
    factory_stage:      pronto (18 arquivos, 3877 MB)
    Bootloader:         UNLOCKED (fastboot)        ← só se modo == fastboot
    Magisk app:         instalado                   ← só se modo == adb-device
```

A partir disso, o script **pula** o que já está pronto:

- `Invoke-Patch` pula se `magisk_patched.img` é mais novo que `boot.img` E `Magisk.apk` (e tem magic `ANDROID!`).
- `Stage-Factory` pula se o staging tem todos os 18 arquivos e o `boot_a.bin` é tão novo quanto o `magisk_patched.img`.
- `Wait-Brom` retorna na hora se o aparelho **já está em BROM/Preloader**.
- `Invoke-Mtk` trata `"Device is already unlocked"` / `"already locked"` como **sucesso** (mtkclient retorna não-zero mas o estado é o desejado — é idempotente).
- `Do-Verify` pula `adb install Magisk.apk` se o pacote `com.topjohnwu.magisk` já existe no aparelho.
- Drivers MTK: `pnputil` já é naturalmente idempotente (reporta "Já existe no sistema"). Use `-SkipDrivers` para nem tentar.

Use **`-Force`** para refazer tudo do zero (ignora `Test-PatchedFresh` / `Test-StageFresh`).

Cenários cobertos:

| Cenário | Comportamento |
|---------|---------------|
| Rodou `root.cmd all` e parou no meio do flash | Re-rodar reusa o staging e o patched; não regrava o `super.img` se você não pedir. Se quer reflashar do zero: `-Force`. |
| Bootloader **já está unlocked** (de outra sessão) via fastboot | `Show-State` mostra `UNLOCKED`; `Do-Unlock` retorna na hora; `Do-Factory` ainda roda `seccfg unlock` (idempotente no mtkclient — tratado como "estado já desejado"). |
| Aparelho **já está em BROM** quando o script chama `Wait-Brom` | Sem espera/instruções, segue direto. |
| Magisk **já instalado** no Android | `Do-Verify` mostra `Magisk app: instalado` e pula `adb install`. |
| `magisk_patched.img` ficou para trás após troca do `Magisk.apk` | mtime do APK > patched → `Test-PatchedFresh` falha → re-patch automático. |

---

## O que cada fase faz

| Fase | Ação |
|------|------|
| **deps** | Instala driver MTK (`drivers\android_winusb.inf` via `pnputil`), garante `platform-tools`, checa o WSL, cria/usa o venv local `.venv` e instala as deps do **mtkclient** (`pip install -r mtkclient\requirements.txt`), localiza/extrai/baixa o firmware (pasta `S7S88A7.DGE.DOOGEE_RU.HB.HJ.AZVFPEYDYT.20220114.V3.03\`), copia a `boot.img` para `work\` e **patcheia com o Magisk** gerando `work\magisk_patched.img`. |
| **factory** | Pede confirmação "FLASH". Monta `work\factory_stage\` com hardlinks NTFS de todas as partições oficiais (e `boot_a.bin` ← `magisk_patched.img`), espera o aparelho em BROM/Preloader (VID `0E8D`, PID `0003`/`2000`), e roda em sequência: `mtk da seccfg unlock` → `mtk wl work\factory_stage` → `mtk da vbmeta 3` → `mtk reset`. |
| **factory-stock** | Igual a `factory` mas mantém a `boot.img` stock no staging (sem `vbmeta 3`) — entrega o aparelho destravado e zerado, sem Magisk. |
| **verify** | Aguarda o ADB voltar (timeout 8 min), orienta concluir o setup e tenta `adb install Magisk.apk`. |
| **patch** | Só (re)gera `magisk_patched.img` a partir do `boot.img` (rápido — não precisa do aparelho). |
| **restore** | `fastboot flash boot work\boot.img` (stock). Só serve se o BL já estiver unlocked (ele é depois do `factory`). |
| **unlock** | Caminho alternativo (sem reinstalar a ROM): espera ADB, confere `sys.oem_unlock_allowed`, reinicia no bootloader e roda `fastboot flashing unlock` (precisa de confirmação na tela). |
| **flash** | Caminho alternativo: `fastboot flash boot work\magisk_patched.img` + `fastboot reboot`. |

Cada espera tem **timeout com sugestões de retry e alternativas** (driver,
porta USB 2.0, combinação de teclas, etc.).

### Partições gravadas pelo factory

Mapa partição → arquivo (slot A; B fica zerado e é populado pelo OTA):

```
vbmeta_a        <- vbmeta.img             cam_vpu1_a  <- cam_vpu1-verified.img
vbmeta_system_a <- vbmeta_system.img      cam_vpu2_a  <- cam_vpu2-verified.img
vbmeta_vendor_a <- vbmeta_vendor.img      cam_vpu3_a  <- cam_vpu3-verified.img
md1img_a        <- md1img-verified.img    gz_a        <- gz-verified.img
spmfw_a         <- spmfw-verified.img     lk_a        <- lk-verified.img
scp_a           <- scp-verified.img       boot_a      <- magisk_patched.img (ou boot.img p/ stock)
sspm_a          <- sspm-verified.img      dtbo_a      <- dtbo-verified.img
tee_a           <- tee-verified.img       logo        <- logo-verified.bin
super           <- super.img (~3.7 GB)    userdata    <- userdata.img
```

`preloader` é gravado **só** com `-IncludePreloader` (risco de brick se a
versão divergir do board — não recomendado).

---

## Solução de problemas (gotchas reais)

### BROM/Preloader (fase `factory`)

- **Aparelho não aparece em BROM (PID `0003`/`2000`):**
  desligue completamente (Power ~15s, espere uns 5s), segure **Volume+ E
  Volume-** juntos e só então plugue o USB. Tente outra **porta USB 2.0**
  (as 3.0 azuis às vezes não enumeram o BROM); troque o cabo se persistir;
  rode `root.cmd deps` para reinstalar `UsbDk` + driver MTK.
- **`mtk da seccfg unlock` falha com erro de chave:**
  o aparelho pode já estar com `seccfg` em estado intermediário. Tente
  rodar `root.cmd factory` de novo, ou execute manualmente
  `python mtkclient\mtk.py da seccfg lock` antes de tentar `unlock`.
- **`mtk wl` para no meio em uma partição:**
  o staging em `work\factory_stage\` é um conjunto de hardlinks NTFS.
  Apague o staging (`Remove-Item -Recurse work\factory_stage`) e rode
  `root.cmd factory` de novo — ele recria do zero.

### Fastboot (caminho alternativo)

- **`fastboot devices` vazio mesmo com a tela em fastboot:** o Windows perdeu o
  vínculo do driver (típico depois que a porta re-enumera). **Desconecte e
  reconecte o cabo**, de preferência numa **porta USB 2.0** (as 3.0 azuis
  costumam falhar com fastboot MTK). Se persistir, rode `root.cmd deps` para
  reinstalar o driver, ou troque o cabo.
- **`fastboot boot img` não funciona:** neste MTK o bootloader **aceita o
  download mas não dá boot pela RAM**. Por isso o script **grava** (`flash`) em
  vez de boot temporário. Não tente `fastboot boot`.
- **Não entra no fastboot:** desligue (segure Power ~15s) e segure
  **Power + Volume CIMA** (ou Volume BAIXO) até aparecer o fastboot.

### Pós-flash

- **Bootloop / travado no logo após o factory:** rare — geralmente significa
  que `vbmeta 3` não foi aplicado ou que `boot_a` patcheado não bate com o
  build. Refaça `root.cmd factory` (ele regenera o staging do zero) ou use
  `root.cmd factory-stock` para sair sem root e diagnosticar.
- **"Orange State" por ~5s no boot:** normal — é o aviso de bootloader
  destravado.

---

## Firmware

A `boot.img` vem do firmware oficial do S97 Pro (baixado do OneDrive oficial da
Doogee). Espelho usado pelo script (publicado pelo dono do aparelho):

- `S7S88A7.DGE.DOOGEE_RU.HB.HJ.AZVFPEYDYT.20220114.V3.03.zip`
- MediaFire: https://www.mediafire.com/file/hfunmjkf512sczx/S7S88A7.DGE.DOOGEE_RU.HB.HJ.AZVFPEYDYT.20220114.V3.03.zip/file

O script só baixa se não achar o zip localmente. Você pode apontar outro com
`-FirmwareZip`.

---

## Alternativa: BootROM/Preloader (mtkclient)

Se o seu aparelho **não permitir `fastboot flashing unlock`**, o caminho é o
**mtkclient** via Preloader/BROM (desbloqueia por `seccfg` e dumpa a `boot`
exata). Não é necessário neste S97 Pro (o unlock por fastboot funcionou), mas
fica como referência:

```bash
git clone https://github.com/bkerler/mtkclient
# device em BROM/Preloader:
python mtk.py da seccfg unlock
python mtk.py r boot boot.img
```

---

## Estrutura

```
root.cmd            Entrada (auto-eleva p/ admin) e dispara o root.ps1
root.ps1            Orquestrador (deps/unlock/flash/verify/restore/patch)
drivers/            Driver MTK ADB/Fastboot (android_winusb.inf, VID_0E8D)
Magisk.apk          Magisk (versão fixada, usada p/ patch e p/ instalar)
work/               Saídas geradas (boot.img, magisk_patched.img, logs)
```

---

## Créditos

- [Magisk](https://github.com/topjohnwu/Magisk) — topjohnwu
- [mtkclient](https://github.com/bkerler/mtkclient) — bkerler (fallback BROM)
- Android platform-tools — Google

Autor: **Guilherme Pinheiro** ([@GuilhermeP96](https://github.com/GuilhermeP96))
