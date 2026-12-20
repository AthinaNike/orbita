# ORBITA: istruzioni per chi lavora sul codice

ORBITA è l'harness personale di Veronica: un'app per Mac derivata da Osaurus
(MIT, import @ `85a5e5b`) che fa girare agenti, memoria e strumenti in locale,
con interfaccia in italiano e grafica HUD propria. Un solo utente, nessun
account, nessun servizio cloud obbligatorio.

I requisiti e il loro stato sono in `orbita/requisiti-orbita.md` nella cartella
del progetto. Ogni cambiamento di comportamento va confrontato con quel
documento.

## Direzione: fork alleggerito

ORBITA non segue più Osaurus funzione per funzione. Si tiene il motore che
serve (agenti e VEGA, memoria, tool, MCP, sandbox, browser, app Apple,
documenti ed email, server locale sulla porta 1338) e si toglie il resto.

- **Backend dei modelli:** Ollama in locale è il backend dei modelli locali. LM Studio
  e server compatibili OpenAI su localhost restano possibili. I provider cloud
  si usano solo se Veronica li aggiunge a mano.
- **Da togliere, un pezzo per PR:** il runtime MLX interno (vMLX, cache,
  download dei modelli da Hugging Face e relative impostazioni), perché i
  modelli locali passano da Ollama; poi le funzioni che ORBITA non usa (canali
  esterni come Discord, Telegram, Slack, WhatsApp e iMessage; abbinamento
  iPhone; Sparkle; Aptabase; Sentry; documenti e script di prova delle release
  di Osaurus). Ogni rimozione toglie anche impostazioni, righe del catalogo,
  guida, test e traduzioni collegate, così non restano controlli morti.
- I nomi interni (`Osaurus…`, `OsaurusCore`, `osaurus.xcworkspace`) restano
  com'erano: rinominarli costa molto e non cambia nulla per chi usa l'app.
- Prima di una rimozione grande, controlla le PR aperte e non toccare file che
  stanno modificando.

## Build e test

Le macchine di Veronica sono Mac con Apple Silicon. Build e test girano solo su
macOS: un container Linux può leggere e modificare il codice ma non compilarlo.

- `make test`: `swift test --package-path Packages/OsaurusCore`.
- `make app` / `make cli`: compilano l'app (`ORBITA.app`) e la CLI con
  `xcodebuild` su `osaurus.xcworkspace`.

Per i test che non hanno bisogno del portachiavi né dei modelli installati:

```bash
OSAURUS_DISABLE_KEYCHAIN_FOR_TESTS=1 \
OSAURUS_TEST_ROOT=/tmp/osaurus-test \
OSU_MODELS_DIR=/tmp/osaurus-test-models \
make test
```

`OSU_MODELS_DIR` su una cartella vuota evita che i test carichino modelli veri
dentro SwiftPM (che non ha i kernel Metal e si ferma con
`MLXArray.swift precondition failed`). I test che richiedono il portachiavi
(per esempio `PluginAgentScopingTests`) falliscono con quel flag: vanno lanciati
senza quando serve la prova reale.

Dopo un fallimento, rilancia solo i test che falliscono con
`swift test --filter`.

## Prova prima di dire "fatto"

- Ogni PR passa `make test` (o almeno i filtri dei test toccati) su macOS.
- Se la modifica tocca tool, agenti, modelli, impostazioni o interfaccia, serve
  anche una prova nell'app compilata: usare il controllo o il tool dal vivo,
  salvare, uscire e rientrare (e rilanciare l'app se c'è persistenza), e
  controllare che il comportamento sia cambiato davvero.
- Le prove di generazione registrano modello, quantizzazione e token/s.
- Se una prova manca, la PR lo dice chiaramente (`PARZIALE` o `BLOCCATO`, con
  cosa manca) e non viene descritta come finita.
- Nei commenti GitHub niente immagini; indicare lo SHA provato.

## Catalogo delle impostazioni (obbligatorio a ogni modifica di impostazioni)

`SettingsSearchIndex` è l'unico catalogo per la ricerca nelle Impostazioni e per
VEGA (`osaurus_help`, azione `find`). Se aggiungi, togli, rinomini, sposti o
cambi l'etichetta di un'impostazione visibile:

1. Aggiorna la riga in
   `Packages/OsaurusCore/Models/Configuration/SettingsSearchIndex.swift`: id,
   scheda, sezione, **titolo esatto mostrato**, parole chiave (anche in
   italiano), `subTab` se serve, `disambiguation` / `declarativeSection` quando
   l'impostazione si confonde o si scrive con `osaurus_config`.
2. Metti lo stesso id sul controllo (`settingsLandingAnchor` / `anchorId`).
3. Aggiorna `Packages/OsaurusCore/Resources/Guide/guide-settings.md` e ogni
   argomento della guida che cita il vecchio percorso.
4. Aggiungi l'etichetta in
   `Packages/OsaurusCore/Tests/Configuration/SettingsSearchSelfFindProbe.swift`.
5. Non creare una seconda lista nel prompt di VEGA: il modello interroga il
   catalogo.

Quando un'impostazione viene rimossa, la sua riga, l'ancora, la guida e il
probe si tolgono nella stessa PR.

## Lingua e identità

- Interfaccia in italiano: ogni testo nuovo visibile ha la traduzione italiana
  in `Localizable.xcstrings`, plurali compresi.
- Nei testi visibili si parla di ORBITA e VEGA, mai di Osaurus. Il nome di VEGA
  viene da `OrbitaBranding.orchestratorName`.
- I nomi di tool e argomenti restano in inglese anche nei prompt in italiano.
- Tema ORBITA di default: HUD scuro, ciano `#4FD8FF`, ambra `#FFB547`.

## Privacy e sicurezza

- Con un modello locale ORBITA funziona senza internet (esclusi ricerca web e
  download dei modelli).
- Niente telemetria, niente crash report, niente aggiornamenti automatici verso
  server esterni.
- ORBITA convive con Osaurus senza toccarne i dati: `it.orbita.app`,
  `~/.orbita`, portachiavi `it.orbita.*`, porta 1338, link `orbita://`,
  comando `orbita`.
- Nessun invio di email, messaggi o altre azioni verso l'esterno senza
  approvazione per singola chiamata.
- I tool documento non leggono né scrivono in cartelle nascoste o fuori dalla
  home, e non sovrascrivono mai l'originale.

## Modelli

- Macchina di riferimento: M2 Pro con 16 GB. Il modello di tutti i giorni deve
  lasciare memoria all'app e al sistema (ordine di 8–12B a 4 bit).
- I parametri di generazione predefiniti vengono dal modello o dal backend
  (`generation_config.json`, Modelfile di Ollama), salvo override esplicito
  dell'utente.
- Niente tag di ragionamento forzati, riparazioni del parser, filtri
  sull'output o modifiche al template per far sembrare un modello coerente. Se
  un modello sbaglia i tool o il ragionamento, si corregge la causa vera o si
  documenta il limite.
- Nessun limite di memoria nascosto: se un caricamento non ci sta, errore
  chiaro che dice quale impostazione o limite si applica.

## Rilasci

Solo quando Veronica lo chiede, e solo su un commit con test verdi.

1. Versione in `App/osaurus.xcodeproj/project.pbxproj`.
2. Build di `ORBITA.dmg` e release GitHub `v<versione>` su
   `AthinaNike/orbita`.
3. `Casks/orbita.rb`: versione e `sha256` del DMG.

## Lavoro con gli agenti

Non avviare sotto-agenti o script che orchestrano altri agenti, salvo richiesta
esplicita di Veronica. Lavora direttamente nella sessione.
