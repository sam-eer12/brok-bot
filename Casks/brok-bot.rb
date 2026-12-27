cask "brok-bot" do
  version "1.1.0"
  sha256 "036e25af4aceb0a0c246bc0709f680456ff744a89f7bcc652151592c6e2f9ee2"

  url "https://github.com/sam-eer12/brok-bot/releases/download/v#{version}/Brok-Bot-macOS-arm64.zip"
  name "Brok Bot"
  desc "Native macOS personal AI agent and multi-agent workspace"
  homepage "https://github.com/sam-eer12/brok-bot"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Brok.app"

  postflight_steps do
    run "/usr/bin/xattr", args: ["-dr", "com.apple.quarantine", "{{appdir}}/Brok.app"]
  end

  uninstall quit: "com.brokbot.mac"
end
