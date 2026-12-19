# Rinnovo del login Claude scaduto — piano di implementazione

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans. Steps use checkbox (`- [ ]`) syntax.

**Obiettivo:** quando il token di un login Claude è scaduto, l'app chiede alla CLI `claude` di rinnovarlo. L'app non rinnova mai da sé.

**Issue:** `mg-i-ant-mor/ai-usage-menubar#57`.

**Stack:** Swift, XCTest, `ProcessRunning` esistente. Nessuna nuova dipendenza. Cartelle sincronizzate: i file nuovi in `AIUsage/` e `AIUsageTests/` non richiedono modifiche al progetto.

## Vincoli

- L'app non chiama l'endpoint di rinnovo e non scrive credenziali (commit `aea85f7`): ruoterebbe il refresh token e scollegherebbe Claude Code. Il codice rimosso riscriveva già il token nuovo nel Keychain, eppure il rinnovo è stato tolto: non basta che il token venga salvato, va provato che una sessione già aperta resti collegata (Task 0).
- Il successo si misura solo rileggendo il Keychain (`expiresAt`), non dall'exit code.
- Nessun consumo di quota. Se è inevitabile, la funzione è opt-in e spenta di default.
- Se la CLI manca o il rinnovo fallisce, resta l'avviso `ClaudeProvider.waitingForRenewal`.
- Test: `xcodebuild test -project AIUsage.xcodeproj -scheme AIUsage -destination 'platform=macOS'`.
- Nessuna attribuzione a Claude in commit e PR. Nessun percorso o account personale nei file del repo.

---

### Task 0: Verifica a token scaduto (blocca tutto il resto)

Non è provato quale comando rinnovi. Osservazione finora: avviando `claude` in modo interattivo, il token non risultava rinnovato subito dopo il primo avvio; dopo un secondo utilizzo sì. Non è noto se sia servito inviare un messaggio.

La modalità interattiva non è tra le prove: l'app dovrebbe chiudere il processo al timeout (`terminateProcessTree` manda SIGKILL ai figli), col rischio di perdere il token appena ruotato. Se rinnova solo quella, l'esito è "Nessuno".

**Preparazione**

- [ ] Provare prima su un login con `CLAUDE_CONFIG_DIR`. L'app desktop di Claude e le sue sessioni usano il login di default e potrebbero rinnovarlo durante la prova.
- [ ] Per il login di default: chiudere l'app desktop e le altre sessioni, e controllare con `pgrep -fl claude`.
- [ ] Subito dopo un rinnovo (mancano più di 420 minuti) aprire un `claude` interattivo per quell'account, inviare un messaggio e lasciarlo aperto e fermo fino a dopo la scadenza. Così la finestra di 5 ore si è già chiusa quando si fa la prova, e resta una sessione su cui controllare il collegamento. Non usare altrimenti quell'account.
- [ ] Usare un terminale normale, non una sessione di Claude Code (erediterebbe le sue variabili di autenticazione).
- [ ] Annotare `claude --version`.

Scegliere il login. Secondo login:

```bash
export CLAUDE_CONFIG_DIR="$HOME/.claude-<nome>"
SERVICE="Claude Code-credentials-$(printf %s "$CLAUDE_CONFIG_DIR" | shasum -a 256 | cut -c1-8)"
```

Login di default (`CLAUDE_CONFIG_DIR` non va impostata):

```bash
unset CLAUDE_CONFIG_DIR
SERVICE="Claude Code-credentials"
```

Funzioni di prova (`left` stampa solo i minuti, mai i token; `run` lancia la CLI come farà l'app: senza TTY, stdin chiuso, cartella neutra):

```bash
left() { security find-generic-password -s "$SERVICE" -w | python3 -c '
import sys, json, time
s = sys.stdin.read().strip()
if not s.startswith("{"): s = bytes.fromhex(s).decode()
print(round((json.loads(s)["claudeAiOauth"]["expiresAt"] / 1000 - time.time()) / 60), "min")'; }
run() { env -C "${TMPDIR:-/tmp}" -u ANTHROPIC_API_KEY -u ANTHROPIC_AUTH_TOKEN -u CLAUDE_CODE_OAUTH_TOKEN claude "$@" </dev/null 2>&1 | cat; left; }
```

**Prove, in quest'ordine.** Eseguire `left` subito prima di ogni comando e partire solo se è negativo. Fermarsi al primo comando che lo rende positivo; per provare i successivi serve un'altra scadenza.

- [ ] A. `run auth status`
- [ ] B. `run -p "/usage" --no-session-persistence --safe-mode --tools "" --model haiku --output-format json`. Controllare nel JSON che il modello non sia stato chiamato (turni, token e costo a zero; nomi dei campi da confermare). Se è stato chiamato, B consuma quota e vale come C.
- [ ] C. `run -p "ok" --model haiku --tools "" --no-session-persistence --safe-mode`

**Controlli sul comando che rinnova**

- [ ] Claude Code resta collegato: inviare un messaggio alla sessione rimasta aperta, poi aprirne una nuova. Se una delle due chiede `/login`, l'approccio va scartato (esito "Nessuno").
- [ ] Quota (per A e B): nella card dell'app non deve comparire una finestra di 5 ore. Un login appena rinnovato viene letto subito.
- [ ] Ripetere sull'altro tipo di login.

**Cosa fare per ciascun esito**

| Esito | `ClaudeLoginRenewer.arguments` | Note |
|---|---|---|
| Rinnova A | `["auth", "status"]` | Task 1–3 |
| Rinnova B senza chiamare il modello | `["-p", "/usage", "--no-session-persistence", "--safe-mode", "--tools", "", "--model", "haiku"]` | Task 1–3 |
| Rinnova solo con una chiamata al modello (C) | `["-p", "ok", "--model", "haiku", "--tools", "", "--no-session-persistence", "--safe-mode"]` | Task 1–4: consuma quota, quindi opt-in. Prima di accettarlo, dirlo all'utente sulla issue |
| Nessuno (serve `/login`, rinnova solo l'interattivo, o una sessione aperta si scollega) | — | Non implementare il rinnovo. Scrivere l'esito sulla issue; unico intervento possibile: l'avviso mostra il comando con `CLAUDE_CONFIG_DIR` dell'account |

- [ ] Scrivere sulla issue #57 versione CLI, comando ed esito.

---

### Task 1: `ClaudeLoginRenewer`

**File:** creare `AIUsage/Providers/Claude/ClaudeLoginRenewer.swift`, `AIUsageTests/ClaudeLoginRenewalTests.swift`.

- [ ] Test (fallisce): per il login di default il processo non riceve `CLAUDE_CONFIG_DIR`; per un secondo login lo riceve identico (la stringa determina il nome del servizio Keychain); le tre variabili di autenticazione sono rimosse; `PATH` è quello della shell di login; la CLI parte in una cartella neutra (un'app avviata dal Finder ha `/`).
- [ ] Implementare:

```swift
/// Asks Claude Code to renew its own login. AI Usage never renews it.
struct ClaudeLoginRenewer: Sendable {
    static let arguments = ["auth", "status"] // dal Task 0
    /// Lungo apposta: chiudere la CLI a metà rinnovo può perdere il nuovo token.
    static let timeout: TimeInterval = 60

    var runner: ProcessRunning = SystemProcessRunner()
    var searchPath: @Sendable () -> String? = { LoginShellEnvironment.shared.value(for: "PATH") }

    func renew(configDirectory: String?) {
        // Un'app grafica ha un PATH minimo: serve quello della shell di login.
        var environment = ["PATH": [searchPath(), "\(NSHomeDirectory())/.local/bin",
                                    "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
            .compactMap { $0 }.joined(separator: ":")]
        environment["CLAUDE_CONFIG_DIR"] = configDirectory
        let unset = ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "CLAUDE_CODE_OAUTH_TOKEN"]
        // CLI assente: `env` esce con 127 e resta l'avviso.
        _ = try? runner.run(
            executable: "/usr/bin/env",
            arguments: ["-C", NSTemporaryDirectory()]
                + unset.flatMap { ["-u", $0] } + ["claude"] + Self.arguments,
            environment: environment,
            timeout: Self.timeout
        )
    }
}
```

Non usare `ProcessEnvironmentReader` per `PATH`: dà la precedenza a quello, minimo, del processo dell'app.

---

### Task 2: Collegamento in `ClaudeProvider`

**File:** modificare `ClaudeProvider.swift`, `ClaudeAuthStore.swift` (`configurationDirectoryOverride()` da `private` a interno), `AIUsage/Store/UsageStore.swift` (riga ~100).

Il rinnovo parte in background: `UsageStore` aspetta tutti i provider prima di aggiornare le card, quindi un'attesa di 60 s le bloccherebbe tutte. Il nuovo token viene letto al refresh successivo (o con Refresh).

- [ ] Scrivere i test del Task 3 (falliscono).
- [ ] `init(..., renewer: ClaudeLoginRenewer? = nil)`: `nil` = nessun rinnovo, così i test esistenti non lanciano la CLI. Il `makeAccountProvider` di default passa lo stesso `renewer`. In `UsageStore` passare `ClaudeLoginRenewer()`.
- [ ] In `fetchPrimary()`, dopo il ciclo sui candidati e prima del `throw` (quindi solo se nessuna fonte ha funzionato):

```swift
if firstFailure == Self.waitingForRenewal, let login = candidates.first {
    renewIfDue(login.oauth)
}
```

- [ ] Aggiungere:

```swift
private(set) var renewalTask: Task<Void, Never>?
private var renewal: (fingerprint: Data, at: Date, strikes: Int)?

/// Only an expired login with a refresh token; a `401` on a current one is
/// not something the CLI would renew. Failures back off like a `429`.
private func renewIfDue(_ oauth: ClaudeOAuth) {
    guard let renewer, renewalTask == nil, authStore.hasExpired(oauth) else { return }
    let fingerprint = Self.fingerprint(oauth)
    let now = dateProvider.now()
    var strikes = 0
    if let renewal, renewal.fingerprint == fingerprint {
        let age = now.timeIntervalSince(renewal.at)
        if age >= 0, age < Self.backoff(strikes: renewal.strikes) { return }
        strikes = renewal.strikes
    }
    renewal = (fingerprint, now, strikes + 1)
    let directory = authStore.configurationDirectoryOverride()
    renewalTask = Task.detached { [weak self] in
        renewer.renew(configDirectory: directory)
        await self?.renewalFinished()
    }
}

private func renewalFinished() { renewalTask = nil }
```

- [ ] In `fetch()`, rinnovare anche gli altri account quando il login di default fallisce (oggi il metodo esce prima di leggerli):

```swift
var snapshot: ProviderSnapshot
do {
    snapshot = try await fetchPrimary()
} catch {
    await renewOtherAccounts()
    throw error
}
```

```swift
/// The card can't show the other accounts without the default one, but
/// their expired logins still renew.
private func renewOtherAccounts() async {
    guard renewer != nil else { return }
    var seen = Set([authStore.account()?.key].compactMap { $0 })
    for directory in accountDirectories() {
        let provider = accountProviders[directory] ?? makeAccountProvider(directory)
        accountProviders[directory] = provider
        if let key = provider.authStore.account()?.key, !seen.insert(key).inserted { continue }
        _ = try? await provider.fetch()
    }
}
```

`waitingForRenewal` implica già la presenza del refresh token (`expiredFailure`). Ritentativi: 5, 10, 20, 40 minuti, poi ogni ora; un token nuovo azzera il conteggio.

---

### Task 3: Test

**File:** `AIUsageTests/ClaudeLoginRenewalTests.swift`. Serve un `ProcessRunning` finto che registra le chiamate e, opzionalmente, scrive un nuovo login in `MemoryKeychain` (`ScriptedProcessRunner` non ha effetti collaterali né registra l'ambiente). Dopo ogni fetch: `await provider.renewalTask?.value`.

- [ ] **Token scaduto:** `testExpiredLoginAsksClaudeCodeToRenewIt` — una sola chiamata, fallimento `waitingForRenewal`, nessuna richiesta HTTP, Keychain invariato.
- [ ] **Rinnovo riuscito:** `testRenewedLoginIsReadOnTheNextRefresh` — il secondo fetch usa il nuovo token.
- [ ] **Rinnovo fallito:** `testFailedRenewalKeepsTheWarningAndBacksOff` — nessun rilancio prima di 5 minuti, uno dopo, il successivo dopo altri 10.
- [ ] `testNoRenewalWithoutRefreshToken` — resta "Token expired. Run `claude` to log in again.".
- [ ] `testNoRenewalForARejectedButCurrentToken` — `401` con token non scaduto.
- [ ] `testNoRenewalWhileAnotherSourceIsCurrent` — Keychain scaduto, file valido.
- [ ] `testEachAccountIsRenewedInItsOwnConfigDirectory` — default sano, secondo login scaduto.
- [ ] `testNoSecondLaunchWhileARenewalIsRunning` — il runner finto resta bloccato su un semaforo, `MutableDateProvider` avanza oltre i 5 minuti (altrimenti basterebbe il backoff a far passare il test), secondo fetch: ancora una sola chiamata.
- [ ] `testOtherAccountsAreRenewedWhenTheDefaultLoginFails` — default non loggato, secondo login scaduto: la CLI parte per il secondo, l'errore del default resta quello mostrato.
- [ ] Suite completa verde, inclusi i test esistenti di `ProviderTests` senza modifiche.

---

### Task 4: Opt-in (solo esito C)

**File:** `AIUsage/Store/AppPreferences.swift`, `AIUsage/Store/UsageStore.swift`, `AIUsage/Views/SettingsView.swift`, `ClaudeLoginRenewer.swift`, `ClaudeProvider.swift`, `AppPreferencesTests`.

- [ ] `renewsClaudeLogin: Bool`, default `false`, persistito come le altre preferenze; la chiave diventa una `nonisolated static let` leggibile fuori dal main actor.
- [ ] `ClaudeLoginRenewer.isEnabled: @Sendable () -> Bool`, default `{ true }`; in `UsageStore` leggere la chiave da `UserDefaults.standard`. `renewIfDue` lo controlla prima di lanciare.
- [ ] Ogni tentativo può consumare quota: dopo 3 tentativi falliti sullo stesso token, fermarsi finché non arriva un login nuovo (`guard strikes < 3`).
- [ ] Toggle "Renew expired Claude logins" con nota: "Sends a one-word prompt through Claude Code. Uses a little quota and can start a 5-hour window."
- [ ] Test: default spento, persiste, spento = nessun processo lanciato, nessun quarto tentativo. Screenshot per la PR; aggiornare `VisualSnapshotTests` se cambia.

---

### Task 5: Documenti e verifica finale

- [ ] `docs/provider-contracts.md`, sezione Claude Code: l'app continua a non rinnovare, ma a token scaduto avvia la CLI (comando, backoff, variabili rimosse). Il messaggio di commit spiega che `aea85f7` resta valido.
- [ ] Verifica reale (obbligatoria: è l'unica che copre il `makeAccountProvider` di default): lasciare scadere un login di default e uno con `CLAUDE_CONFIG_DIR`, avviare l'app dal Finder (non da terminale), controllare che le card tornino aggiornate e che `claude`, anche una sessione già aperta, sia ancora collegato.
- [ ] Branch e PR su `mg-i-ant-mor/ai-usage-menubar` (stessa base delle ultime PR).

## Criteri di accettazione → dove

| Criterio | Task |
|---|---|
| Rinnovo senza interventi, per ogni account | 2, 3 (`testEachAccount…`, `testOtherAccounts…`), 5 |
| Claude Code resta collegato | 0, 1 (timeout lungo), 5 |
| Nessun consumo di quota, o opt-in | 0, 4 |
| Tentativi limitati | 2 (backoff), 3 |
| CLI assente o rinnovo fallito: avviso attuale | 1, 3 (`testFailedRenewal…`: la CLI assente è un fallimento come gli altri) |
| Test: scaduto, riuscito, fallito | 3 |

## Punti da controllare in review

- **Login di default che fallisce.** Gli altri account vengono rinnovati ma non mostrati (commento a `ClaudeProvider.swift:67`). Limite preesistente, fuori da questa issue.
- **429 attivo.** `probe` si ferma sul backoff prima di controllare la scadenza: il rinnovo di quel login aspetta fino a un'ora.
- **Claude Code aperto mentre l'app lancia la CLI.** Il coordinamento del rinnovo è affidato alla CLI; il Task 0 lo prova con una sessione ferma, non con una che sta lavorando.
- **`settings.json` che punta a un altro provider** (es. `ANTHROPIC_BASE_URL`). La CLI potrebbe non rinnovare il token Anthropic: il backoff limita i tentativi.
- **Segnalazioni upstream** (`anthropics/claude-code#81937`, `#89490`): a volte il rinnovo in modalità headless fallisce e serve `/login`.
