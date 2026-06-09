# Doogee S97 Pro — Root automatizado (ADB/Fastboot + Magisk)

Scripts para **rootear o Doogee S97 Pro** (MediaTek MT6785, Android 11, A/B)
de forma o mais autônoma possível no **Windows**, pelo caminho **ADB/Fastboot**
— sem precisar entrar em BootROM/Preloader.

O processo: desbloqueia o bootloader via `fastboot`, extrai a `boot.img` do
firmware oficial, patcheia com o **Magisk** (rodando o `boot_patch.sh` oficial
dentro do **WSL**) e grava de volta com `fastboot flash boot`.

> ⚠️ **APAGA TODOS OS DADOS.** O desbloqueio do bootloader (`fastboot flashing
> unlock`) faz wipe de fábrica no primeiro boot. Faça backup antes.

> ⚠️ Use por sua conta e risco. Rootear destrava o aparelho e pode afetar
> garantia, banking apps e OTAs. Foi testado **somente no Doogee S97 Pro EEA**;
> a `boot.img` é específica do modelo — não use em outro aparelho.

---

## Pré-requisitos

- Windows 10/11 (testado no 11) com **PowerShell** e permissão de administrador.
- **WSL** com uma distro (ex.: Debian): `wsl --install -d Debian`.
- **Python 3** no PATH (só para extrair zip/apk).
- Cabo USB e **Depuração USB** habilitada no aparelho.

O resto (platform-tools, driver MTK, firmware) o script baixa/instala sozinho.

---

## Uso rápido

1. Conecte o aparelho **ligado no Android**, com **Depuração USB** ligada.
2. Dê duplo-clique em **`root.cmd`** (ele pede admin) — ou no terminal:

   ```bat
   root.cmd            :: faz tudo: deps -> unlock -> flash -> verify
   ```

3. Siga as instruções na tela. Há **3 ações físicas inevitáveis** (o script
   pausa e orienta em cada uma):
   - ligar **"Desbloqueio de OEM"** nas Opções do desenvolvedor;
   - **confirmar o unlock na tela do celular** (Volume + Power);
   - eventualmente **reconectar o cabo USB** para o Windows revincular o driver
     de fastboot (veja *Solução de problemas*).

Ao final, instale/abra o **Magisk** (o script tenta `adb install Magisk.apk`).

### Fases isoladas

```bat
root.cmd deps      :: drivers + platform-tools + WSL + baixa firmware + patch
root.cmd unlock    :: habilita/checa OEM unlock e roda fastboot flashing unlock
root.cmd flash     :: grava a magisk_patched.img e reinicia
root.cmd verify    :: aguarda o boot e instala o Magisk.apk
root.cmd restore   :: REGRAVA a boot.img stock (recuperação de bootloop)
root.cmd patch     :: só (re)gera a magisk_patched.img a partir do firmware
```

Opções (passe depois da fase): `-SkipDrivers`, `-AssumeYes`,
`-FirmwareZip "C:\caminho\firmware.zip"`.

---

## O que cada fase faz

| Fase | Ação |
|------|------|
| **deps** | Instala o driver MTK (`drivers\android_winusb.inf` via `pnputil`), garante o `platform-tools`, checa o WSL, localiza/baixa o firmware (MediaFire) e **extrai a `boot.img`**, e por fim **patcheia com o Magisk** gerando `work\magisk_patched.img`. |
| **unlock** | Espera o ADB, confere `sys.oem_unlock_allowed`, reinicia no bootloader e roda `fastboot flashing unlock` (você confirma na tela). |
| **flash** | `fastboot flash boot work\magisk_patched.img` + `fastboot reboot`. |
| **verify** | Aguarda o wipe/boot e orienta instalar o app Magisk. |
| **restore** | `fastboot flash boot work\boot.img` (stock) — desfaz o root / sai de bootloop. |

Cada espera tem **timeout com sugestões de retry e alternativas** (driver,
porta USB 2.0, combinação de teclas, etc.).

---

## Solução de problemas (gotchas reais)

- **`fastboot devices` vazio mesmo com a tela em fastboot:** o Windows perdeu o
  vínculo do driver (típico depois que a porta re-enumera). **Desconecte e
  reconecte o cabo**, de preferência numa **porta USB 2.0** (as 3.0 azuis
  costumam falhar com fastboot MTK). Se persistir, rode `root.cmd deps` para
  reinstalar o driver, ou troque o cabo.
- **`fastboot boot img` não funciona:** neste MTK o bootloader **aceita o
  download mas não dá boot pela RAM**. Por isso o script **grava** (`flash`) em
  vez de boot temporário. Não tente `fastboot boot`.
- **Bootloop / travado no logo após o flash:** a `boot.img` pode não bater com
  o seu build. Rode **`root.cmd restore`** para voltar à boot stock e
  reconsiderar a versão do firmware.
- **Não entra no fastboot:** desligue (segure Power ~15s) e segure
  **Power + Volume CIMA** (ou Volume BAIXO) até aparecer o fastboot.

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
