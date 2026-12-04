# Analisi: porting di AI Usage su Windows (.NET)

Stato: bozza di analisi, 2026-12-04. Nessun codice scritto.

## 1. Obiettivo e perimetro

Un'app Windows che fa la stessa cosa della versione macOS: un'icona nella
system tray che mostra le quote dei provider AI leggendo le credenziali che le
CLI e gli editor hanno già salvato sulla macchina, senza mai chiederne di nuove.

Restano invariati i principi di `docs/provider-contracts.md`: niente scansione
di log locali, nessuna credenziale chiesta all'utente, un token rinnovato viene
riscritto solo nella sorgente da cui è stato letto.

Fuori perimetro per la prima versione: finestra Statistiche, storico,
aggiornamenti automatici, riordino dei provider con drag & drop.

## 2. Perché .NET e non Swift su Windows

| | Swift su Windows | .NET (scelto) |
| --- | --- | --- |
| Riuso logica | alto (6,6k righe di provider) | nessuno, si riscrive |
| UI tray | binding Win32 immaturi | WPF/WinUI + NotifyIcon, maturi |
| Packaging/update | da costruire a mano | Velopack pronto |
| Competenze | solo Swift | stack già usato |

La logica dei provider è fatta di chiamate HTTP, parsing JSON e regole di
refresh: in C# si riscrive in modo lineare. Per non perdere l'allineamento,
il contratto (`provider-contracts.md`) e le fixture JSON dei test diventano la
fonte comune (§7).

## 3. Stack proposto

| Esigenza | macOS oggi | Windows |
| --- | --- | --- |
| Runtime | Swift / SwiftUI | .NET 10, WPF |
| Icona tray + popup | `NSStatusItem` + `NSPopover` (`MenuBarController`) | `H.NotifyIcon.Wpf` + finestra popup senza bordi |
| Icona con percentuale | `MenuBarStatusImageRenderer` | icona generata a runtime (`DrawingVisual` → `.ico` 16/32 px) |
| Preferenze | `UserDefaults` (`AppPreferences`) | JSON in `%APPDATA%\AI Usage\settings.json` |
| Segreti | Keychain (`SystemAccess.swift`) | Credential Manager via P/Invoke `CredRead`/`CredWrite` |
| Avvio al login | `SMAppService` | `HKCU\Software\Microsoft\Windows\CurrentVersion\Run` |
| Aggiornamenti | Sparkle + `appcast.xml` | Velopack (feed su GitHub Releases) |
| HTTP | `HTTPClient` | `HttpClient` + `System.Text.Json` |
| SQLite (Cursor, Devin, storico) | `/usr/bin/sqlite3`, `SQLite` | `Microsoft.Data.Sqlite` |
| Variabili d'ambiente | `LoginShellEnvironment` (shell di login) | ambiente del processo + `HKCU\Environment` riletto a ogni refresh |
| Processi locali (Antigravity) | `lsof`, `ps` (`LocalProcessInspector`) | WMI `Win32_Process.CommandLine` + `GetExtendedTcpTable` |
| Grafici (fase 3) | Swift Charts | LiveCharts2 o ScottPlot |

Nota su `LoginShellEnvironment`: su Windows l'app avviata al login eredita
l'ambiente di Explorer, quindi una variabile impostata dopo (es. `ZAI_API_KEY`,
`KIRO_API_KEY`) non si vede finché non si rilegge `HKCU\Environment`.

## 4. Provider per provider

Legenda fattibilità: **Alta** = sorgente nota e in chiaro su file;
**Media** = sorgente probabile, da verificare su una macchina Windows;
**Bassa** = dipende da formati o storage non documentati.

Endpoint, header e mapping restano identici a `provider-contracts.md`; cambia
solo da dove si leggono le credenziali.

### Claude Code — Alta
- macOS: Keychain `Claude Code-credentials` (+ variante con hash di
  `CLAUDE_CONFIG_DIR`), poi `~/.claude/.credentials.json`.
- Windows: Claude Code non usa il Keychain; il login sta in
  `%CLAUDE_CONFIG_DIR%\.credentials.json` o `%USERPROFILE%\.claude\.credentials.json`.
- Il ramo Keychain sparisce, resta solo quello su file, refresh compreso
  (riscrittura con controllo di "generazione", come oggi).
- Da verificare: che nessuna versione recente usi il Credential Manager.

### Codex — Alta
- macOS: `$CODEX_HOME/auth.json`, `~/.config/codex/auth.json`, `~/.codex/auth.json`,
  poi Keychain `Codex Auth`.
- Windows: `%CODEX_HOME%\auth.json`, poi `%USERPROFILE%\.codex\auth.json`.
  Se l'utente ha `cli_auth_credentials_store = "keyring"`, il login sta nel
  Credential Manager.
- Da verificare: il nome esatto del target nel Credential Manager in modalità keyring.

### Kiro — Alta
- macOS e Windows: `~/.aws/sso/cache/kiro-auth-token.json` (`-cli.json`), quindi
  `%USERPROFILE%\.aws\sso\cache\...` su Windows; poi `KIRO_API_KEY`.
- Stessa logica: si legge solo la registrazione client indicata da
  `clientIdHash`, si riscrive il file preservando i campi sconosciuti, si
  valida `region` con la stessa regex.

### Z.ai — Alta
- `ZAI_API_KEY`, poi `settings.json` di Claude Code (`%USERPROFILE%\.claude\settings.json`),
  poi `auth.json` di OpenCode.
- Da verificare: il percorso di OpenCode su Windows (probabilmente
  `%USERPROFILE%\.local\share\opencode\auth.json`, perché segue le convenzioni XDG).

### GitHub Copilot — Media
- macOS: `~/.config/github-copilot/apps.json|hosts.json`, `~/.config/gh/hosts.yml`,
  poi Keychain `gh:github.com`.
- Windows (probabile): `%LOCALAPPDATA%\github-copilot\apps.json|hosts.json`;
  `gh` usa `%APPDATA%\GitHub CLI\hosts.yml` e salva il token nel Credential
  Manager (target `gh:github.com:<utente>`).
- Da verificare: entrambi i percorsi e il formato del target.

### Grok — Media
- macOS: `~/.grok/auth.json`. Windows (probabile): `%USERPROFILE%\.grok\auth.json`.
- Da verificare che la CLI Grok giri su Windows e dove scriva.

### Cursor — Bassa
- Editor: `%APPDATA%\Cursor\User\globalStorage\state.vscdb`. Da Cursor 3.27 i
  token sono cifrati (`cursor-safe-storage:v1:`). Su Windows la safe storage di
  Electron usa DPAPI con chiave in `Local State`, quindi **tecnicamente** un
  processo dello stesso utente potrebbe decifrarla. Su macOS AI Usage sceglie
  di non farlo: proposta di mantenere la stessa scelta (decisione aperta, §9).
- CLI: su macOS i token sono nel Keychain (`cursor-access-token`,
  `cursor-refresh-token`). Da verificare se la CLI Cursor gira su Windows e se
  usa il Credential Manager.
- Rischio: senza CLI leggibile, Cursor su Windows mostra solo "accedi con
  `agent login`" o non funziona affatto.

### Antigravity — Bassa
- Token: Keychain `gemini` / account `antigravity` (letto via `/usr/bin/security`).
  Su Windows è probabilmente nel Credential Manager; nome del target da scoprire.
- Lo `User-Agent` porta `os_type=darwin`: su Windows va `os_type=windows;
  arch=amd64|arm64`. Google risponde in base all'identità, quindi va testato
  con un account reale che i gruppi Gemini/Argon arrivino comunque.
- Fallback locale (quando Google risponde 403): oggi usa `lsof`/`ps` per
  trovare `language_server` o `agy` e la loro porta. Su Windows: WMI per la
  riga di comando (`--csrf_token`, `--ide_name`), `GetExtendedTcpTable` per
  le porte in ascolto del PID. `ANTIGRAVITY_CSRF_TOKEN` passato da `agy` ai
  figli non è leggibile da un altro processo su Windows senza privilegi
  aggiuntivi: il fallback via `agy` potrebbe non essere realizzabile.
- La cache privata del token derivato va spostata in
  `%APPDATA%\AI Usage\antigravity-auth.json`, protetta con DPAPI.

### Devin — Bassa
- macOS: `~/.local/share/devin/credentials.toml`, poi `state.vscdb` dell'app Devin.
- Windows: percorso della CLI sconosciuto; l'app probabilmente in
  `%APPDATA%\Devin\User\globalStorage\state.vscdb`. Lettura con
  `Microsoft.Data.Sqlite` al posto di `/usr/bin/sqlite3`.

### Riepilogo

| Provider | Fattibilità | MVP |
| --- | --- | --- |
| Claude Code | Alta | sì |
| Codex | Alta | sì |
| Kiro | Alta | sì |
| Z.ai | Alta | sì |
| GitHub Copilot | Media | fase 2 |
| Grok | Media | fase 2 |
| Cursor | Bassa | fase 3, dopo verifica |
| Antigravity | Bassa | fase 3, dopo verifica |
| Devin | Bassa | fase 3, dopo verifica |

## 5. Cosa si riscrive, con la dimensione di partenza

| Area macOS | Righe | Destino |
| --- | --- | --- |
| Provider (client, mapper, auth store) | ~6.600 | riscrittura 1:1 in C#, solo i path cambiano |
| Store (`UsageStore`, `AppPreferences`, pace/budget) | parte di ~4.900 | riscrittura, logica pura |
| Views + MenuBar | parte di ~4.900 | nuova UI WPF, più semplice per l'MVP |
| Infrastructure (`ProcessRunner`, `SystemAccess`, `LocalProcessInspector`) | ~700 | equivalenti Win32 (§3) |
| Services (login, update) | piccoli | Registry + Velopack |

## 6. Rischi

1. **Sorgenti credenziali non verificate** (Copilot, Grok, Cursor, Antigravity,
   Devin): è il rischio principale. Va fatto un giro di verifica su una macchina
   Windows con le CLI installate e loggate, prima di stimare quei provider.
2. **Identità client verso endpoint non documentati**: Antigravity e Claude
   rispondono diversamente in base allo User-Agent; un valore "Windows" potrebbe
   ricevere meno dati.
3. **Due basi di codice divergono**: ogni modifica a un contratto va fatta due
   volte. Mitigazione in §7.
4. **SmartScreen**: senza certificato di firma, l'installer mostra l'avviso
   "app non riconosciuta". Serve un certificato OV/EV o la firma tramite Azure
   Trusted Signing (costo ricorrente).
5. **Antivirus/EDR aziendali**: un'app che legge token di altre applicazioni e
   ispeziona processi e porte può essere segnalata.
6. **Concorrenza sui file di login**: su Windows un file aperto dalla CLI può
   essere bloccato in scrittura; il refresh deve tollerare `IOException` come
   errore temporaneo, non come logout.

## 7. Allineamento tra le due app

- `docs/provider-contracts.md` resta la specifica unica; ogni sezione provider
  aggiunge una riga "Windows: sorgente credenziali".
- Le risposte JSON usate dai test Swift si spostano in una cartella condivisa
  (es. `fixtures/providers/<provider>/*.json`) con i valori attesi; i test
  C# leggono gli stessi file. Una modifica di mapping che rompe una delle due
  app si vede in CI.
- Codice Windows nello stesso repository, cartella `windows/`, con un job CI
  separato su `windows-latest`.

## 8. Fasi

1. **MVP**: tray con icona/percentuale, popup con le righe di quota, Claude,
   Codex, Kiro, Z.ai, avvio al login, impostazioni minime. Installer Velopack
   non firmato per uso interno.
2. **Fase 2**: Copilot, Grok, firma del codice, aggiornamenti automatici.
3. **Fase 3**: Cursor, Antigravity, Devin (se la verifica lo consente),
   storico e finestra Statistiche.

Prima della fase 1 serve la verifica del §6.1 almeno per i provider dell'MVP.

## 9. Decisioni aperte

1. Cursor su Windows: mantenere il "non decifriamo la safe storage" anche se
   DPAPI lo renderebbe possibile? (Proposta: sì, stessa policy di macOS.)
2. Stesso repository (`windows/`) o repository separato?
3. WPF o WinUI 3? (Proposta: WPF, più semplice per un'app tray e senza
   dipendenza da Windows App SDK.)
4. Supporto Windows on ARM fin dall'MVP?
5. Budget per il certificato di firma.
