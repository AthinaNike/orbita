cask "orbita" do
  version "0.2.0"
  sha256 "8f0e9dab6176a1e9865a6e505a044cc4daac32cf6a3ac0ccda056e9693b2b390"

  url "https://github.com/AthinaNike/orbita/releases/download/v#{version}/ORBITA.dmg"
  name "ORBITA"
  desc "Local AI agents, memory and tools, derived from Osaurus"
  homepage "https://github.com/AthinaNike/orbita"

  depends_on arch: :arm64
  depends_on macos: :sequoia

  app "ORBITA.app"
  binary "#{appdir}/ORBITA.app/Contents/Helpers/osaurus", target: "orbita"

  zap trash: [
    "~/.orbita",
    "~/.orbita-instances",
    "~/Library/Caches/it.orbita.app",
    "~/Library/HTTPStorages/it.orbita.app",
    "~/Library/Preferences/it.orbita.app.plist",
    "~/Library/Saved Application State/it.orbita.app.savedState",
  ]

  caveats <<~EOS
    ORBITA is not signed with an Apple Developer ID. The first time you open
    it, macOS blocks it: open System Settings > Privacy & Security and click
    "Open Anyway" next to the ORBITA message.
  EOS
end
