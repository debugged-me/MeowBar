# Homebrew cask for MeowBar.
#
# To publish: create a repo named "homebrew-meowbar" under debugged-me, push
# this file to Casks/meowbar.rb there, and users can then:
#   brew tap debugged-me/meowbar
#   brew trust --cask debugged-me/meowbar/meowbar
#   brew install --cask debugged-me/meowbar/meowbar
cask "meowbar" do
  version "1.3"
  # Update with the GitHub release asset digest for each version.
  sha256 "19ab0fc56a4bb1fd78f9b3b389e944f248cb08d434cc519b666a685ee0ef77e3"

  url "https://github.com/debugged-me/MeowBar/releases/download/v#{version}/MeowBar.dmg"
  name "MeowBar"
  desc "Claude Code, Codex and Devin usage limits in your menu bar"
  homepage "https://github.com/debugged-me/MeowBar"

  depends_on macos: :sonoma
  depends_on arch: :arm64

  app "MeowBar.app"

  zap trash: [
    "~/Library/Application Support/MeowBar",
    "~/Library/Preferences/com.meowbar.app.plist",
  ]
end
