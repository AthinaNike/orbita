<h1 align="center">ORBITA</h1>

<p align="center">
  <strong>La tua intelligenza artificiale, sul tuo Mac.</strong><br>
  Agenti, memoria e strumenti che girano in locale, senza abbonamenti e senza cloud obbligatorio.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Mac-Apple%20Silicon-black?logo=apple" alt="Apple Silicon">
  <img src="https://img.shields.io/badge/macOS-15.5%2B-black" alt="macOS 15.5+">
  <img src="https://img.shields.io/badge/licenza-MIT-blue" alt="Licenza MIT">
</p>

---

## Cos'è

ORBITA è un'app per Mac che fa girare modelli di intelligenza artificiale **direttamente sul tuo computer**. Ci chatti come con ChatGPT, ma il modello è sul tuo disco: le conversazioni restano tue, e funziona anche senza internet.

Con ORBITA puoi:

- **chattare con modelli locali** (scaricati da Hugging Face), o collegare un provider cloud se vuoi;
- **creare agenti** con istruzioni, strumenti e memoria propri;
- **cercare sul web** con DuckDuckGo (gratis, senza chiavi), con Brave e Bing come riserva;
- **usare strumenti**: file, browser, app di Apple, plugin e server MCP;
- **automatizzare** lavori ricorrenti con i workflow;
- **esporre un server locale** compatibile con le API di OpenAI, Anthropic e Ollama, per usare i tuoi modelli da altre app.

ORBITA è una versione personalizzata di [Osaurus](https://github.com/osaurus-ai/osaurus) (vedi [Crediti](#crediti)).

## Installazione

### Requisiti

- Un Mac con chip **Apple Silicon** (M1 o successivi).
- **macOS 15.5** (Sequoia) o successivo.
- Spazio su disco per i modelli: da 2–3 GB per i più piccoli a decine di GB per i più grandi.

### Con Homebrew (consigliato)

Se non hai ancora Homebrew, installalo da [brew.sh](https://brew.sh). Poi, nel Terminale:

```bash
brew tap athinanike/orbita https://github.com/AthinaNike/orbita
```

```bash
brew install --cask orbita
```

Per aggiornarla in futuro:

```bash
brew upgrade --cask orbita
```

### A mano

Scarica `ORBITA.dmg` dall'ultima [release](https://github.com/AthinaNike/orbita/releases/latest), aprilo e trascina **ORBITA** nella cartella **Applicazioni**.

### Il primo avvio: "Apri comunque"

ORBITA non è firmata con un account sviluppatore Apple, quindi la prima volta macOS la blocca con un avviso del tipo *"ORBITA" non può essere aperta*. È normale, e va fatto una volta sola:

1. Prova ad aprire ORBITA e chiudi l'avviso (premi **Fine**, non "Sposta nel Cestino").
2. Apri **Impostazioni di Sistema → Privacy e sicurezza**.
3. Scorri in basso: vicino a *"ORBITA" è stata bloccata…* premi **Apri comunque**.
4. Conferma con la password del Mac o con Touch ID, poi premi **Apri**.

Dalle volte successive si apre normalmente con un doppio clic.

## Differenze rispetto a Osaurus

ORBITA tiene tutto sul tuo Mac. Rispetto a Osaurus sono state **tolte** queste funzioni, che dipendevano da componenti o servizi non open source:

- la sincronizzazione delle chat tra Mac e iPhone, e gli agenti eseguiti su un altro Mac;
- le chiamate dell'agente all'iPhone;
- la condivisione dei modelli con i Mac vicini (i modelli si scaricano direttamente da Hugging Face);
- la chat cifrata (TEE) con l'Osaurus Router e la sua ricerca web "premium";
- gli aggiornamenti automatici verso i server di Osaurus.

Inoltre ORBITA **convive con Osaurus** sullo stesso Mac senza toccarne i dati:

| | ORBITA | Osaurus |
|---|---|---|
| Identificativo app | `it.orbita.app` | `com.dinoki.osaurus` |
| Cartella dati | `~/.orbita` | `~/.osaurus` |
| Portachiavi | voci `it.orbita.*` | voci Osaurus |
| Porta del server locale | `1338` | `1337` |
| Link | `orbita://` | `osaurus://` |
| Comando da Terminale | `orbita` | `osaurus` |

Le chat sono salvate in locale, in `~/.orbita/conversations`.

## Compilare da sorgente

Servono **Xcode** (con il Metal Toolchain) e **git-lfs**.

```bash
git clone https://github.com/AthinaNike/orbita.git
```

```bash
cd orbita && git lfs pull
```

```bash
make app XCODEBUILD_FLAGS='-skipPackagePluginValidation -skipMacroValidation CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER='
```

L'app compilata si trova in `build/DerivedData/Build/Products/Release/osaurus.app` (nel Finder compare come **ORBITA**). La compilazione Release richiede parecchio tempo; durante le build lunghe puoi anteporre `caffeinate -i` al comando, così il Mac non va in stop.

Test rapidi del pacchetto principale:

```bash
OSAURUS_DISABLE_KEYCHAIN_FOR_TESTS=1 OSAURUS_TEST_ROOT=/tmp/orbita-test OSU_MODELS_DIR=/tmp/orbita-test-models make test
```

I nomi interni del codice (moduli Swift, file, prefissi `Osaurus…`) sono rimasti quelli del progetto originale, per poter seguire più facilmente gli aggiornamenti di Osaurus.

## Crediti

ORBITA deriva da **[Osaurus](https://github.com/osaurus-ai/osaurus)**, di Osaurus, Inc., distribuito con licenza MIT. Tutto il lavoro di base (motore dei modelli, agenti, strumenti, interfaccia) è loro: grazie! 🦖

Le modifiche di ORBITA sono di Veronica, con la stessa licenza MIT. Vedi [LICENSE](LICENSE).

ORBITA non è un prodotto di Osaurus, Inc. e non è affiliata a loro.
