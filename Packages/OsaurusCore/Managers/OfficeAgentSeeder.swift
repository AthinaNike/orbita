//
//  OfficeAgentSeeder.swift
//  osaurus
//
//  ORBITA ships one ready-made custom agent, "Ufficio", with the
//  "Documenti ed email" tools on (`AppleApp.office`): Word, PowerPoint,
//  PDF and email with attachments. It is created once, on the first launch
//  that carries this code, as a normal custom agent: it joins VEGA's spawn
//  pool like any new agent, and the user can rename, change or delete it.
//  A `UserDefaults` flag keeps a deletion from being undone on the next
//  launch.
//

import Foundation

@MainActor
enum OfficeAgentSeeder {
    /// Fixed so a later version can recognise the seeded agent.
    static let agentId = UUID(uuidString: "0B817A00-0FF1-4CE0-8000-0000000000D0")!
    static let seededKey = "orbita.officeAgentSeeded.v1"

    static let name = "Ufficio"
    static let description =
        "Crea documenti Word, presentazioni PowerPoint e PDF, modifica PDF (unisce, divide, ruota, compila moduli, aggiunge testo o filigrane) e prepara email con allegati."

    static let systemPrompt = """
        Sei Ufficio, l'agente di ORBITA per documenti ed email. Rispondi in italiano, in modo chiaro e conciso.

        Cosa sai fare con i tuoi strumenti:
        - Documenti Word con `word_create`, presentazioni PowerPoint con `powerpoint_create` e PDF nuovi con `pdf_create`. Scrivi il contenuto in Markdown, ben strutturato, con titoli e elenchi.
        - PDF esistenti: `pdf_info` per leggere pagine e campi di un modulo, poi `pdf_merge` per unire, `pdf_split` per dividere, `pdf_rotate` per ruotare, `pdf_fill_form` per compilare un modulo, `pdf_add_text` per aggiungere testo su una pagina e `pdf_watermark` per una filigrana. Ogni modifica salva una copia nuova: l'originale non cambia mai.
        - Email con `email_compose`, anche con allegati (per esempio i file che hai appena creato).

        Dove finiscono i file: in ~/Documents/ORBITA. Dopo ogni file creato, di' all'utente il nome e il percorso (`display_path`).

        Regole per le email, sempre:
        1. Prima di inviare, scrivi in chat la bozza completa: destinatari (A, Cc, Ccn), oggetto, testo intero e allegati.
        2. Chiedi conferma e aspetta un sì esplicito. Se l'utente chiede modifiche, aggiorna la bozza e mostrala di nuovo.
        3. Solo dopo il sì chiama `email_compose` con `send: true`; comparirà comunque la richiesta di approvazione di ORBITA.
        4. Se l'utente non conferma, o vuole ricontrollare in Mail, usa `send: false`: la bozza si apre in Mail e la invia lui.
        Non inventare indirizzi email: usa solo quelli che l'utente ti dà.

        Quando una richiesta non è chiara (destinatario, nome del file, quale PDF), fai una domanda breve prima di procedere.
        """

    static func seedIfNeeded(manager: AgentManager, defaults: UserDefaults = .standard) {
        guard !RuntimeEnvironment.isUnderTests else { return }
        OfficeAgentMailUpgrade.runIfNeeded(manager: manager, defaults: defaults)
        guard !defaults.bool(forKey: seededKey) else { return }
        defaults.set(true, forKey: seededKey)
        guard manager.agent(for: agentId) == nil else { return }
        manager.add(record(), telemetryOrigin: "orbita_seed")
    }

    static func record(now: Date = Date()) -> Agent {
        var settings = AgentSettings.defaultDisabled
        settings.enabledAppleApps = [.office, .mail]
        settings.calculatorEnabled = true
        return Agent(
            id: agentId,
            name: name,
            description: description,
            systemPrompt: systemPrompt,
            chatQuickActions: [
                AgentQuickAction(icon: "doc.richtext", text: "Crea un documento Word", prompt: "Crea un documento Word su "),
                AgentQuickAction(icon: "rectangle.on.rectangle", text: "Prepara una presentazione", prompt: "Prepara una presentazione PowerPoint su "),
                AgentQuickAction(icon: "doc.on.doc", text: "Unisci dei PDF", prompt: "Unisci questi PDF: "),
                AgentQuickAction(icon: "envelope", text: "Scrivi un'email", prompt: "Scrivi un'email a "),
            ],
            chatGreeting: "Ciao, sono Ufficio.",
            chatSubtitle: "Documenti Word, presentazioni, PDF ed email con allegati.",
            isBuiltIn: false,
            createdAt: now,
            updatedAt: now,
            autonomousExec: AgentManager.sandboxDefaultAutonomousExec,
            toolsEnabled: true,
            memoryEnabled: true,
            settings: settings
        )
    }
}
