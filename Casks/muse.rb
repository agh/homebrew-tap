require "cgi/escape"
require "openssl"

# Muse offers its DMG without signing in only through its Sparkle appcast, as a
# signed fbcdn.net URL that expires within days, which is why homebrew/cask
# disabled its muse cask. This strategy reads the appcast at download time and
# fetches its newest enclosure. With no checksum to pin, it checks the download
# against the enclosure's EdDSA signature and Muse's Sparkle public key, as
# Muse's own updater does.
class MuseAppcastDownloadStrategy < CurlDownloadStrategy
  # SUPublicEDKey from Muse.app's Info.plist.
  SPARKLE_PUBLIC_KEY = "disxTjHFQiufTKeFl5u0U+72690NzNIoqakG/XAEasw=".freeze
  # DER prefix of an Ed25519 SubjectPublicKeyInfo (RFC 8410).
  ED25519_SPKI_PREFIX = ["302a300506032b6570032100"].pack("H*").freeze

  def resolve_url_basename_time_file_size(url, timeout: nil)
    url = enclosure.fetch(:url) if url == self.url
    super
  end

  # The appcast serves a DMG. Left to itself, Homebrew would name the download
  # after the CDN host in its query string and the symlink after appcast.xml.
  def parse_basename(_url, search_query: true)
    "Muse.dmg"
  end

  def fetch(timeout: nil)
    super
    return if signed?(cached_location)

    cached_location.unlink
    raise CurlDownloadStrategyError.new(url, "the download does not match the appcast's Sparkle signature")
  end

  private

  # `brew install` can't load rexml, an optional gem in Homebrew's audit and
  # livecheck groups, so the appcast's flat items are read with patterns.
  def enclosure
    @enclosure ||= begin
      result = curl_output("--fail", "--location", url)
      raise CurlDownloadStrategyError.new(url, result.stderr.strip) unless result.success?

      newest = result.stdout.scan(%r{<item\b.*?</item>}m).filter_map do |item|
        next if item.include?("<sparkle:channel")

        tag = item[/<enclosure\b[^>]*>/m].to_s
        attributes = tag.scan(/([\w:]+)\s*=\s*(?:"([^"]*)"|'([^']*)')/).to_h do |name, double, single|
          [name, CGI.unescapeHTML(double || single)]
        end
        next if attributes["url"].to_s.empty?

        build = item[%r{<sparkle:version>\s*(\d+)\s*</sparkle:version>}, 1] || attributes["sparkle:version"]
        [build.to_i, attributes]
      end.max_by(&:first)
      raise CurlDownloadStrategyError.new(url, "the appcast offers no download") if newest.nil?

      { url: newest.last.fetch("url"), signature: newest.last["sparkle:edSignature"].to_s }
    end
  end

  def signed?(path)
    key = OpenSSL::PKey.read(ED25519_SPKI_PREFIX + SPARKLE_PUBLIC_KEY.unpack1("m0"))
    key.verify(nil, enclosure.fetch(:signature).unpack1("m0"), path.binread)
  rescue ArgumentError, OpenSSL::PKey::PKeyError
    false
  end
end

cask "muse" do
  version :latest
  sha256 :no_check

  url "https://www.facebook.com/endo/release/appcast.xml?channel=production",
      using: MuseAppcastDownloadStrategy
  name "Muse"
  desc "AI assistant for managing tasks, projects, and long-term goals"
  homepage "https://muse.ai/"

  depends_on macos: :sequoia

  app "Muse.app"

  uninstall quit: "com.meta.endo"

  zap trash: [
    "~/Library/Application Support/com.meta.endo",
    "~/Library/Caches/com.meta.endo",
    "~/Library/HTTPStorages/com.meta.endo",
    "~/Library/Preferences/com.meta.endo.plist",
    "~/Library/WebKit/com.meta.endo",
  ]

  caveats <<~EOS
    Turn off locked use in Muse before uninstalling it. Locked use adds a plug-in
    to this Mac's screen-unlock policy, and the service that restores the policy
    ships inside Muse.app; this cask removes neither.
  EOS
end
