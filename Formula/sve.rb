class Sve < Formula
  desc "Native Apple Silicon (M1-M4) video engine: Metal 3, MetalFX, VideoToolbox ML & FoundationModels"
  homepage "https://github.com/Bwillou1/getalmix"
  head "https://github.com/Bwillou1/getalmix.git", branch: "main"
  license "AGPL-3.0-only"

  depends_on :macos => :sonoma
  depends_on arch: :arm64

  def install
    cd "silicon-video-engine" do
      system "swift", "build", "--disable-sandbox", "-c", "release"
      bin.install ".build/release/sve"
      bin.install "sve-menu.sh" => "sve-menu"
    end
  end

  def caveats
    <<~EOS
      Quick start:
        sve info
        sve ask "What is HDR in 2 sentences?"
        sve chat
        sve automaster --in video.mp4 --out master_4k.mp4

      Optional interactive arrow-key menu (Charmbracelet Gum, MIT License):
        brew install gum && sve-menu
    EOS
  end

  test do
    output = shell_output("#{bin}/sve info")
    assert_match "Apple", output
  end
end
