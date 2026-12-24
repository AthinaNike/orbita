cask "orbita" do
  version "0.4.0"
  sha256 "b3fdc692b65fced30b2b58a712ab10bc0cc82542457136dd1d32e54d822d428f"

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
