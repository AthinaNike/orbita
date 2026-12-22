# ORBITA: requisiti dell'harness

Versione 0.2 · 16 dicembre 2026 · basata sul codice di `athinanike/orbita` (`main` @ `6383df4`, ORBITA 0.3.0, con le PR 2, 4, 5, 6 e 7 unite).

## Come leggere questo documento

Ogni requisito ha un codice (RF = funzionale, RNF = non funzionale) e uno stato:

| Stato | Significato |
|---|---|
| ✅ Fatto | Presente su `main` |
| ✅ 0.3.0 | Arrivato con la 0.3.0 (PR 7, documenti ed email): nel codice, ma senza ancora una prova dal vivo registrata nell'app |
| 🔶 Parziale | Il motore esiste nel codice ma non è esposto dove serve, oppure copre solo una parte |
| ✅ 0.4.0 | Preparato per la 0.4.0: provato con i controlli automatici, la prova nell'app è nella lista di prova della release |
| ❌ Manca | Da fare |

I nomi interni del codice (`Osaurus…`, `OsaurusCore`) restano quelli del progetto originale perché rinominarli costa molto e non cambia nulla per chi usa l'app. Dalla 0.4.0 ORBITA è un fork alleggerito e non segue più Osaurus funzione per funzione.

---

## 1. Scopo e contesto

ORBITA è l'harness personale di Veronica: un'app per Mac basata su Osaurus (licenza MIT, import @ `85a5e5b`) che fa girare agenti, memoria e strumenti in locale, con interfaccia in italiano, grafica HUD propria e senza servizi cloud obbligatori.

**Macchina di riferimento:** MacBook con M2 Pro e 16 GB di memoria unificata, macOS 15.5 o successivo, modelli serviti da Ollama (in alternativa LM Studio).

**Utente:** una persona sola (Veronica). Nessun account, nessuna sincronizzazione tra dispositivi.

---

## 2. Requisiti funzionali

### 2.1 Modelli e backend

| ID | Requisito | Stato |
|---|---|---|
| RF-01 | Collegare **Ollama** in locale come provider senza chiave (preset `ollama`, istruzioni `ollama serve` / `ollama pull`). | ✅ Fatto |
| RF-02 | Collegare **LM Studio** (`http://localhost:1234/v1`) e qualsiasi server compatibile OpenAI su localhost, senza autenticazione. | ✅ Fatto (onboarding "Use LM Studio or Ollama") |
| RF-03 | I modelli locali passano **solo da Ollama o LM Studio**: niente motore MLX interno e niente download da Hugging Face dentro ORBITA (restano i download delle voci e della dettatura). | ✅ 0.4.0 |
| RF-04 | Provider cloud (OpenAI, Anthropic, OpenRouter…) solo se aggiunti esplicitamente dall'utente; nessuno attivo di default. Osaurus Router tolto dal codice. | ✅ 0.4.0 |
| RF-05 | I parametri di generazione predefiniti vengono dal backend che esegue il modello (il Modelfile di Ollama, le impostazioni di LM Studio o del provider), salvo override esplicito dell'utente (regola di `AGENTS.md`). | ✅ Fatto (ereditato da Osaurus) |
| RF-06 | Selettore modello senza colonne o voci di servizi Osaurus non usati. | ✅ Fatto |
| RF-07 | Collegare con un clic dalla Home un server ORBITA/Ollama locale già acceso come provider. | ✅ Fatto (PR 4) |
| RF-08 | Server locale di ORBITA compatibile con le API OpenAI, Anthropic e Ollama su **porta 1338**, per usare i modelli da altre app. | ✅ Fatto |
| RF-09 | Indicazione dei modelli consigliati per 16 GB (taglia e quantizzazione che stanno in memoria con margine per l'app e il contesto). | ❌ Manca |

### 2.2 Agenti

| ID | Requisito | Stato |
|---|---|---|
| RF-10 | **VEGA** è l'orchestratore integrato: risponde in chat, delega ai sotto-agenti e coordina la squadra. Nome mostrato ovunque come VEGA (`OrbitaBranding.orchestratorName`). | ✅ Fatto |
| RF-11 | Prompt di sistema e onboarding presentano VEGA come parte di ORBITA, non di Osaurus. | ✅ Fatto |
| RF-12 | Persona di VEGA e sezione Squadra in italiano quando l'interfaccia è in italiano, con nomi di tool e argomenti invariati. | ✅ Fatto (PR 5, 6) |
| RF-13 | Agenti personalizzati con istruzioni, tool, memoria, azioni rapide e saluto propri; ogni nuovo agente entra nel pool di delega di VEGA. | ✅ Fatto |
| RF-14 | Agente predefinito **Ufficio**, creato una sola volta al primo avvio, con il gruppo "Documenti ed email" attivo; rinominabile ed eliminabile senza che ricompaia. | ✅ 0.3.0 |
| RF-15 | Ufficio ha anche i tool di **lettura e modifica** di Word, PowerPoint e PDF (vedi 2.4) e di **lettura** della posta (vedi 2.5). | ❌ Manca |
| RF-16 | Agenti di partenza (template) con descrizioni e istruzioni in italiano. | ✅ Fatto (PR 5) |
| RF-17 | Progetti con istruzioni per agente, archivio e aggiunta di documenti. | ✅ Fatto |

### 2.3 Tool generali

| ID | Requisito | Stato |
|---|---|---|
| RF-20 | Ricerca web gratuita con **DuckDuckGo** come motore di default, Brave e Bing come riserva; nessuna ricerca "premium". | ✅ Fatto |
| RF-21 | Tool su file in una cartella di lavoro scelta: `file_read`, `file_write`, `file_edit`, `file_copy`, ricerca, shell in sandbox. | ✅ Fatto |
| RF-22 | Tool delle app Apple per agente: Calendario, Promemoria, Contatti, Note, Mail, Messaggi, Mappe, Musica, Comandi rapidi. | ✅ Fatto |
| RF-23 | Browser, computer use, plugin e server MCP. | ✅ Fatto (ereditati) |
| RF-24 | Workflow per lavori ricorrenti, con widget in Home. | ✅ Fatto |
| RF-25 | Memoria per agente (attivabile per singolo agente). | ✅ Fatto |
| RF-26 | **Rimossi**: sync chat Mac/iPhone, agenti su altri Mac, chiamate all'iPhone, condivisione modelli con Mac vicini, chat cifrata TEE, aggiornamenti verso i server Osaurus. Dalla 0.4.0 anche: account e servizi cloud Osaurus (Router, Workspaces, accesso ai siti, condivisione e negozio dei modelli di workflow, relay), abbinamento iPhone, canali Discord, Telegram, Slack, WhatsApp e iMessage, motore MLX interno, generazione di immagini e video in locale, riconoscimento dei dati personali con un modello AI. L\'app Messaggi resta disponibile per gli agenti; come canali restano email, n8n e HTTP personalizzato. | ✅ 0.4.0 |

### 2.4 Documenti: Word, PowerPoint, PDF

Situazione in breve: il **motore** di lettura e modifica di Word, PowerPoint ed Excel esiste già su `main` (`DocumentEditService`, `DOCXEditor`, `PPTXEditor`, `PDFEditor`), ma è raggiungibile solo dai tool cartella `file_read` / `file_edit`, cioè quando l'agente lavora dentro una cartella scelta. Il gruppo "Documenti ed email" arrivato con la 0.3.0 (quello che ha Ufficio) per Word e PowerPoint **crea soltanto**; per i PDF modifica e legge le informazioni di base.

**Regole comuni (0.3.0, da mantenere per tutti i tool nuovi):**

- RF-30 · I file creati finiscono in `~/Documents/ORBITA`; mai sovrascritti (` (2)`, ` (3)`…). ✅ 0.3.0
- RF-31 · Ogni modifica salva una **copia nuova**; l'originale non cambia mai. ✅ 0.3.0 (solo PDF)
- RF-32 · Input accettati: un nome in `~/Documents/ORBITA` o un percorso nella home; mai cartelle nascoste (`~/.ssh`, `~/.orbita`…). ✅ 0.3.0
- RF-33 · Dopo ogni file creato o modificato, l'agente indica nome e percorso. ✅ 0.3.0

#### Word (.docx)

| ID | Requisito | Stato |
|---|---|---|
| RF-34 | Creare un documento Word da Markdown/HTML (`word_create`). | ✅ 0.3.0 |
| RF-35 | **Leggere** un .docx: testo completo e struttura con paragrafi e tabelle numerati. | 🔶 Parziale: `file_read` (anche `mode: "structure"`) lo fa su `main`, ma solo dentro una cartella di lavoro; manca un tool `word_read` nel gruppo Ufficio |
| RF-36 | **Modificare** un .docx: sostituire testo, inserire o eliminare paragrafi, cambiare celle di tabella, aggiungere sezioni in Markdown, salvando una copia. | 🔶 Parziale: `file_edit` con `replace_text`, `insert_paragraph`, `delete_paragraph`, `set_table_cell`, `append_markdown` esiste ma modifica **sul posto** e solo in una cartella di lavoro; manca `word_edit` con copia nuova |
| RF-37 | Mantenere formattazione, stili e immagini non toccati dalla modifica. | 🔶 Il `DOCXEditor` lavora sull'XML e preserva il resto; da verificare su documenti reali di Veronica |
| RF-38 | Convertire un .docx in PDF. | ❌ Manca |

#### PowerPoint (.pptx)

| ID | Requisito | Stato |
|---|---|---|
| RF-40 | Creare una presentazione da `slides` (titolo + punti) o Markdown (`powerpoint_create`). | ✅ 0.3.0 |
| RF-41 | **Leggere** un .pptx: testo di ogni slide e forme numerate. | 🔶 Parziale: `file_read` su `main`, solo in cartella di lavoro; manca `powerpoint_read` |
| RF-42 | **Modificare** un .pptx: sostituire testo, impostare il testo di una forma, duplicare, eliminare e riordinare slide, salvando una copia. | 🔶 Parziale: `file_edit` con `replace_text`, `set_slide_text`, `duplicate_slide`, `delete_slide`, `reorder_slides` esiste, sul posto; manca `powerpoint_edit` |
| RF-43 | Aggiungere slide nuove a una presentazione esistente e leggere/scrivere le note del relatore. | ❌ Manca (nessuna operazione nel `PPTXEditor`) |
| RF-44 | Convertire un .pptx in PDF. | ❌ Manca |

#### PDF

| ID | Requisito | Stato |
|---|---|---|
| RF-50 | Creare un PDF da Markdown/HTML (`pdf_create`). | ✅ 0.3.0 |
| RF-51 | Informazioni su un PDF: pagine, dimensioni, inizio del testo, campi dei moduli (`pdf_info`). | ✅ 0.3.0 |
| RF-52 | **Leggere** il testo completo di un PDF, per pagine, con OCR se è scansionato. | 🔶 Parziale: `file_read` lo fa (anche `pages: "3-5"` e OCR), solo in cartella di lavoro; `pdf_info` dà solo l'inizio del testo |
| RF-53 | Unire, dividere, ruotare (`pdf_merge`, `pdf_split`, `pdf_rotate`). | ✅ 0.3.0 |
| RF-54 | Compilare un modulo (`pdf_fill_form`). | ✅ 0.3.0 |
| RF-55 | Aggiungere testo su una pagina (`pdf_add_text`) e filigrana (`pdf_watermark`). | ✅ 0.3.0 |
| RF-56 | Eliminare e riordinare pagine, aggiungere note ed evidenziazioni. | 🔶 Parziale: operazioni `delete_pages`, `reorder_pages`, `add_note`, `highlight` esistono in `PDFEditor` (via `file_edit`), non esposte nel gruppo Ufficio |

**Proposta per chiudere i buchi (RF-15, 35, 36, 41, 42, 52, 56):** aggiungere al gruppo "Documenti ed email" i tool `word_read`, `word_edit`, `powerpoint_read`, `powerpoint_edit`, `pdf_read` e `pdf_edit`, che riusano `DocumentEditService` (stesso motore di `file_read`/`file_edit`, validazione prima del salvataggio) con le regole RF-30…33: input dalla home, risultato sempre in una copia nuova in `~/Documents/ORBITA`. Così Ufficio lavora sui documenti senza bisogno di scegliere una cartella di lavoro.

### 2.5 Email

| ID | Requisito | Stato |
|---|---|---|
| RF-60 | Preparare un'email in Mail con destinatari, oggetto, testo e **allegati** (`email_compose`); di default apre una **bozza**. | ✅ 0.3.0 |
| RF-61 | **Conferma obbligatoria prima di ogni invio**, su due livelli: (1) l'agente mostra in chat la bozza completa (A, Cc, Ccn, oggetto, testo intero, allegati) e aspetta un sì esplicito; (2) ORBITA mostra comunque la propria card di approvazione a **ogni** chiamata con `send: true`, che non si può mettere su "Consenti sempre". | ✅ 0.3.0 |
| RF-62 | Se l'utente non conferma o vuole ricontrollare, la bozza si apre in Mail e la invia lui (`send: false`). | ✅ 0.3.0 |
| RF-63 | L'agente non inventa indirizzi: usa solo quelli dati dall'utente. | ✅ 0.3.0 (solo come regola nel prompt) |
| RF-64 | Allegati fino a 25 MB in totale. | ✅ 0.3.0 |
| RF-65 | **Leggere** la posta: elenco caselle, messaggi, lettura, ricerca, thread (`mail_mailboxes`, `mail_list`, `mail_read`, `mail_search`, `mail_thread`). | 🔶 Parziale: esiste su `main` nel gruppo Mail, ma Ufficio ha solo il gruppo "Documenti ed email"; va attivato anche Mail per Ufficio o spiegato come farlo |
| RF-66 | Rispondere a un'email (`mail_reply`) con la stessa conferma obbligatoria di RF-61. | 🔶 Esiste nel gruppo Mail con approvazione; da verificare che segua la stessa regola di conferma in chat |
| RF-67 | Salvare gli allegati di un'email ricevuta in `~/Documents/ORBITA` per poi leggerli o modificarli. | ❌ Manca |

### 2.6 Interfaccia

| ID | Requisito | Stato |
|---|---|---|
| RF-70 | Tema ORBITA di default: HUD scuro, ciano `#4FD8FF`, ambra `#FFB547`, sfondo spaziale. | ✅ Fatto |
| RF-71 | Home in stile HUD (pannelli Progetti attivi, Accessi attivi, server). | ✅ Fatto |
| RF-72 | Identità propria: nome, icona, avatar e logo ORBITA, nessun dinosauro né riferimento a Osaurus nei testi. | ✅ Fatto (PR 2; verificare eventuali testi residui con "Osaurus") |
| RF-73 | Interfaccia interamente in **italiano**, compresi plurali, permessi di macOS e widget. | ✅ Fatto (PR 2, 5, 6) |
| RF-74 | Richieste di accesso ben visibili (cornice "RICHIESTA DI ACCESSO") e registro delle ultime 50 decisioni in Home. | ✅ Fatto (`OrbitaAccessLog`) |

### 2.7 Impostazioni

| ID | Requisito | Stato |
|---|---|---|
| RF-80 | Ogni impostazione visibile è nel catalogo `SettingsSearchIndex` con titolo esatto, ancora, guida `guide-settings.md` e probe di test (regola di `AGENTS.md`). | ✅ Fatto (con la riga `agents.appleApps.office`) |
| RF-81 | Per agente: gruppi di tool attivabili, livello di approvazione per tool (Auto / Chiedi / Nega), memoria, modello. | ✅ Fatto |
| RF-82 | Gruppo "Documenti ed email" in Abilità → Tool, con i tool documento su Auto e `email_compose` su Chiedi. | ✅ 0.3.0 |
| RF-83 | Impostazione per scegliere la cartella di output dei documenti (oggi fissa `~/Documents/ORBITA`). | ❌ Manca |

---

## 3. Requisiti non funzionali

### 3.1 Privacy e funzionamento offline

| ID | Requisito | Stato |
|---|---|---|
| RNF-01 | Con un modello locale, ORBITA funziona **senza internet** (esclusi ricerca web e download dei modelli). | ✅ Fatto |
| RNF-02 | Nessuna telemetria d'uso: Aptabase tolto dal codice. | ✅ 0.4.0 |
| RNF-03 | Nessun aggiornamento automatico verso server esterni: Sparkle tolto dal codice; aggiornamenti via Homebrew. | ✅ 0.4.0 |
| RNF-04 | Nessun invio di crash report: Sentry tolto dal codice. | ✅ 0.4.0 |
| RNF-05 | Chat salvate solo in locale (`~/.orbita/conversations`, archivio SQLite al posto di OsaurusSync). | ✅ Fatto |
| RNF-06 | I tool documento ed email lavorano tutto in locale: niente Python, niente rete, niente credenziali (PDFKit, emitter interni, Mail via AppleScript). | ✅ 0.3.0 |

### 3.2 Sicurezza

| ID | Requisito | Stato |
|---|---|---|
| RNF-10 | Convivenza con Osaurus senza toccarne i dati: `it.orbita.app`, `~/.orbita`, portachiavi `it.orbita.*`, porta 1338, link `orbita://`, comando `orbita`. | ✅ Fatto |
| RNF-11 | Nessun invio di email, messaggio o altra azione verso l'esterno senza approvazione per singola chiamata (RF-61). | ✅ 0.3.0 per l'email |
| RNF-12 | I tool documento non leggono né scrivono in cartelle nascoste o fuori dalla home. | ✅ 0.3.0 |
| RNF-13 | I tool di modifica non distruggono mai l'originale: copia nuova, oppure validazione e scambio atomico (`DocumentEditService`). | ✅ 0.3.0 / ✅ `file_edit` |
| RNF-14 | Shell e codice girano in sandbox; i permessi di macOS (Contatti, Mail, Calendario…) si chiedono solo quando un tool li usa. | ✅ Fatto |
| RNF-15 | Server locale raggiungibile solo da localhost di default. | 🔶 Da verificare nelle impostazioni del server |

### 3.3 Prestazioni e risorse (M2 Pro, 16 GB)

| ID | Requisito | Stato |
|---|---|---|
| RNF-20 | Un modello locale da usare tutti i giorni deve lasciare memoria libera all'app e al sistema: ordine di grandezza 7–8B in Q4 con contesto moderato. Nessun limite nascosto: se un caricamento non ci sta, errore chiaro che dice quale impostazione o limite si applica. | 🔶 Regola in `AGENTS.md`; manca la guida RF-09 |
| RNF-21 | Ogni prova di generazione registra token/s. | Regola di prova |
| RNF-22 | Le operazioni sui documenti non bloccano l'interfaccia e si possono annullare (la lettura PDF già controlla l'annullamento tra le pagine). | 🔶 Parziale |
| RNF-23 | Limiti: file da modificare fino a 200 MB, 50 operazioni per modifica, allegati email 25 MB. | ✅ Fatto |

### 3.4 Qualità, test e rilascio

| ID | Requisito | Stato |
|---|---|---|
| RNF-30 | Ogni modifica passa `make test` (con `OSAURUS_DISABLE_KEYCHAIN_FOR_TESTS=1` e `OSAURUS_TEST_ROOT`) e, per tool e agenti, una prova dal vivo nell'app compilata. | Regola |
| RNF-31 | I tool della 0.3.0 vanno provati su Mac: `swift test --filter 'Office\|AppleApp\|SettingsSearch\|ToolOutputSchema\|BuiltinToolResilience'`, poi .docx/.pptx aperti in Word/Keynote, PDF reali, email con allegato in bozza e poi invio con card. | ❌ Da fare: la PR 7 è stata unita senza una prova dal vivo registrata |
| RNF-32 | Distribuzione con Homebrew (`brew install --cask orbita`) e DMG; app non firmata, primo avvio con "Apri comunque". | ✅ Fatto (cask 0.2.0) |
| RNF-33 | Nomi interni del codice invariati (`Osaurus…`). | ✅ Fatto |

---

## 4. Cosa manca, in ordine di priorità

1. **Provare dal vivo i tool della 0.3.0** (RNF-31): Word, PowerPoint, PDF ed email sono nel codice ma senza una prova registrata nell'app.
2. **Lettura e modifica di Word e PowerPoint per Ufficio** (RF-15, 35, 36, 41, 42): nuovi tool `word_read`, `word_edit`, `powerpoint_read`, `powerpoint_edit` sopra `DocumentEditService`, con copia nuova.
3. **Lettura PDF completa e altre modifiche PDF** (RF-52, 56): `pdf_read`, `pdf_edit` (elimina/riordina pagine, note, evidenziazioni).
4. **Lettura posta per Ufficio** (RF-65, 66, 67): attivare il gruppo Mail sull'agente, stessa regola di conferma per le risposte, salvataggio allegati.
5. Aggiunte minori: slide nuove e note del relatore (RF-43), conversione Word/PPT in PDF (RF-38, 44), cartella di output configurabile (RF-83), guida ai modelli per 16 GB (RF-09).
