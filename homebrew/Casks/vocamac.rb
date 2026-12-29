# Mirror of the cask published in VocaHQ/homebrew-vocamac, which is what
# `brew install --cask vocamac` actually reads. `update-homebrew-cask.yml`
# rewrites `version` and `sha256` in THAT repo on every release publish and
# never touches this file, so keep this copy in sync by hand when anything
# other than the version changes.
cask "vocamac" do
  version "1.4.1"
  sha256 "45b08be3fad06ed5d970bd0777e291e0a56bd2c2d61579b09c1afea598105bd7"

  url "https://github.com/VocaHQ/vocamac/releases/download/v#{version}/VocaMac-#{version}-arm64.dmg"
  name "VocaMac"
  desc "Local voice-to-text dictation powered by WhisperKit"
  homepage "https://vocamac.com/"

  livecheck do
    url :url
    strategy :github_latest
  end

  conflicts_with cask: "vocamac-nightly"
  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "VocaMac.app"

  zap trash: [
    "~/Library/Application Support/VocaMac",
    "~/Library/Caches/com.vocamac.app",
    "~/Library/Preferences/com.vocamac.app.plist",
    "~/Library/Saved Application State/com.vocamac.app.savedState",
  ]
end
