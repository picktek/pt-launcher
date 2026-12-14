cask "pt-launcher" do
  version "1.0,10"
  sha256 "486fcaa0297a99c97d54d74245601d14cab2e19469203a3dae0a641a16f174ed"

  url "https://github.com/picktek/pt-launcher/releases/download/v#{version.csv.first}-build#{version.csv.second}/PT-Launcher-#{version.csv.first}-#{version.csv.second}.zip"
  name "PT Launcher"
  desc "Separate Claude and Codex desktop profiles"
  homepage "https://github.com/picktek/pt-launcher"

  livecheck do
    url :url
    regex(/^v?(\d+(?:\.\d+)+)-build(\d+)$/i)
    strategy :github_latest do |json, regex|
      match = json["tag_name"]&.match(regex)
      next if match.blank?

      "#{match[1]},#{match[2]}"
    end
  end

  depends_on macos: :sonoma

  app "PT Launcher.app"

  uninstall quit: "com.picktek.pt-launcher"

  # Profile libraries (default ~/Developer/_pt_launcher) and the managed
  # /Applications/pt-claude-*.app and pt-codex-*.app copies hold user data and
  # are intentionally left in place.
  zap trash: [
    "~/Library/Application Scripts/com.picktek.pt-launcher",
    "~/Library/Application Scripts/com.picktek.pt-launcher.desktop-usage",
    "~/Library/Caches/com.picktek.pt-launcher.desktop-install",
    "~/Library/Containers/com.picktek.pt-launcher",
    "~/Library/Containers/com.picktek.pt-launcher.desktop-usage",
  ]
end
