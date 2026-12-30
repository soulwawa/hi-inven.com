#!/usr/bin/env ruby

require "fileutils"
require "json"
require "nokogiri"
require "pathname"
require "uri"
require "yaml"

ROOT = Pathname(__dir__).join("..").expand_path
POLICIES = {
  "hi-inven-dev.json" => "dev",
  "hi-inven-testflight.json" => "testflight",
  "hi-inven.json" => "production"
}.freeze
SEMVER = /\A\d+\.\d+\.\d+\z/

def check(condition, message)
  abort "FAIL: #{message}" unless condition
end

def version(value)
  check(value.is_a?(String) && SEMVER.match?(value), "invalid version: #{value.inspect}")
  value.split(".").map(&:to_i)
end

POLICIES.each do |file, channel|
  policy = JSON.parse(ROOT.join(file).read)
  check(policy["schemaVersion"] == 1, "#{file} schemaVersion")
  check(policy["channel"] == channel, "#{file} channel")

  minimum = version(policy["minimumVersion"])
  recommended = version(policy["recommendedVersion"])
  check((recommended <=> minimum) >= 0, "#{file} recommendedVersion must be >= minimumVersion")

  active = minimum != [0, 0, 0] || recommended != [0, 0, 0]
  next unless active

  uri = URI.parse(policy["appStoreURL"].to_s)
  check(uri.is_a?(URI::HTTPS) && uri.host == "apps.apple.com", "#{file} needs an App Store URL")
end

ruby_options = RUBY_VERSION.start_with?("4.") ? { "RUBYOPT" => "-r#{ROOT.join('script/ruby4_compat.rb')}" } : {}
check(system(ruby_options, "bundle", "exec", "jekyll", "build", chdir: ROOT.to_s), "Jekyll build")

%w[index.html privacy/index.html support/index.html blog/index.html release/index.html].each do |file|
  check(ROOT.join("_site", file).file?, "missing built page: #{file}")
end

# A release note must be accompanied by a review of the home demo, even when
# the existing footage still matches the new build.
latest = ROOT.glob("_posts/????-??-??-v*.md").filter_map do |post|
  match = post.basename.to_s.match(/\A\d{4}-\d{2}-\d{2}-v(\d+)-(\d+)-(\d+)\.md\z/)
  match.captures.map(&:to_i) if match
end.max
home = Nokogiri::HTML(ROOT.join("_site/index.html").read)
screen = home.at_css(".hero-demo-screen")
video = screen&.at_css("video")
source = video&.at_css('source[type="video/mp4"]')
check(latest && source, "missing release note or home demo")
build = URI.parse(source["src"].to_s).query.to_s.delete_prefix("v=")
check(build.match?(/\A#{Regexp.escape(latest.join("."))}-[1-9]\d*(?:-r\d+)?\z/),
      "review the home demo for #{latest.join('.')} and update demo_reviewed_build in index.html")
check(%w[autoplay muted loop playsinline].all? { |attr| video.key?(attr) }, "home demo playback settings")
check(source["media"] == "(prefers-reduced-motion: no-preference)", "home demo motion preference")
poster = "/assets/media/app-demo-poster.jpg?v=#{build}"
check(video["poster"] == poster && screen["style"].to_s.include?("url('#{poster}')"), "home poster and reduced-motion image differ")
check(source["src"] == "/assets/media/app-demo.mp4?v=#{build}", "home video URL differs from the reviewed build")
%w[app-demo-poster.jpg app-demo.mp4].each do |name|
  file = ROOT.join("assets/media", name)
  built = ROOT.join("_site/assets/media", name)
  check(file.size? && built.file? && FileUtils.compare_file(file, built), "missing or changed home media: #{name}")
end

POLICIES.each_key do |file|
  check(JSON.parse(ROOT.join("_site", file).read) == JSON.parse(ROOT.join(file).read), "built policy differs: #{file}")
end

%w[AGENTS.md README.md docs script].each do |path|
  check(!ROOT.join("_site", path).exist?, "internal material included in site: #{path}")
end

measurement_id = YAML.safe_load(ROOT.join("_config.yml").read)["ga4_measurement_id"]
check(measurement_id.nil? || /\AG-[A-Z0-9]{10}\z/.match?(measurement_id), "valid analytics ID or removed setting")
Dir.glob(ROOT.join("_site", "**", "*.html")).each do |file|
  html = File.read(file)
  check(html.scan('id="site-analytics"').length == (measurement_id ? 1 : 0), "analytics include count: #{file}")
  check(html.include?(%Q(data-measurement-id="#{measurement_id}")), "configured analytics ID: #{file}") if measurement_id
end
check(ROOT.join("_site/assets/js/analytics.js").read == ROOT.join("assets/js/analytics.js").read, "built analytics script differs")

puts "PASS: policies, Jekyll output, home demo #{build} and single analytics include"
