cask "wispad" do
  # Toujours la dernière release : aucun commit à faire ici quand une version sort. Wispad se met ensuite à jour seul.
  version :latest
  sha256 :no_check

  url "https://github.com/samirmedani/wispad/releases/latest/download/Wispad.dmg"
  name "Wispad"
  desc "Voice dictation that types wherever the cursor is"
  homepage "https://github.com/samirmedani/wispad"

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Wispad.app"

  uninstall quit: "com.yatofix.wispad"

  zap trash: [
    "~/Library/Application Support/Wispad",
    "~/Library/Caches/com.yatofix.wispad",
    "~/Library/HTTPStorages/com.yatofix.wispad",
    "~/Library/HTTPStorages/com.yatofix.wispad.binarycookies",
    "~/Library/Preferences/com.yatofix.wispad.plist",
    "~/Library/Saved Application State/com.yatofix.wispad.savedState",
  ]
end
