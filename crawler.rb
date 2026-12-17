# frozen_string_literal: true

require "relaton/iso/data_fetcher"
require "rbconfig"
require "bundler"
require "yaml"
require_relative "pubid_check"

# The reusable crawler workflow forwards inputs as
#   ruby crawler.rb <args> <secrets.args>
# so ARGV looks like ["iso-open-data-all"?, "<token>"?]. Pick out the source
# mode (if the dispatch passed one) and treat the remaining arg as the token.
source = ARGV.find { |a| a.start_with?("iso-open-data") }
token  = (ARGV - [source].compact).last
ENV["GITHUB_TOKEN"] = token if token

def apply_joint_identifiers
  path = File.join(__dir__, "joint-identifiers.yaml")
  return unless File.exist?(path)

  YAML.load_file(path).each do |file, additions|
    target = File.join(__dir__, file)
    next unless File.exist?(target)

    item = Relaton::Iso::Item.from_yaml(File.read(target, encoding: "UTF-8"))
    Array(additions).each do |addition|
      existing = item.docidentifier.find do |did|
        did.type.to_s == addition["type"] &&
          did.content.to_s == addition["content"]
      end
      if existing
        existing.primary = true if addition["primary"]
      else
        item.docidentifier << Relaton::Bib::Docidentifier.new(
          content: addition["content"],
          type: addition["type"],
          primary: addition["primary"],
        )
      end
    end
    File.write(target, item.to_yaml, encoding: "UTF-8")
  end
end

# Stop here, before anything is wiped or saved, if pubid cannot parse ISO ids.
PubidCheck.verify!

# Fetch into `data/` and rebuild `index-v2` (parsed with pubid v2).
#
# The feed has no delta API, so DataFetcher either skips entirely (when the
# feed's `Last-Modified` is unchanged) or does a full replace — wiping `data/`
# and the v2 index in step, after its short-circuit check, so nothing stale
# lingers. It returns true only when it actually rebuilt. `iso-open-data-all`
# forces a rebuild by ignoring the short-circuit.
rebuilt = Relaton::Iso::DataFetcher.fetch(source)

# Re-apply the joint-identifier overlay after every crawl (including a
# skipped one), so an ISO Open Data rebuild does not drop CIE designations
# that the feed does not carry.
apply_joint_identifiers

# Persist the `Last-Modified` short-circuit state. The reusable crawler workflow
# only auto-commits `data/*` and `index*.yaml`; other files must be staged
# explicitly (as the sibling data repos do for their index files), or
# `last_modified.txt` never survives between CI runs and the short-circuit can
# never trigger.
system("git", "add", "last_modified.txt") if File.exist?("last_modified.txt")

# Rebuild `index-v1` (the released gem line, identifiers parsed with pubid v1)
# only when the data actually changed. pubid v1 and the pubid v2 loaded above
# both define `Pubid::Iso::Identifier` and cannot coexist in one process, so run
# it in a separate process with its own bundle. It rebuilds from scratch, so it
# stays in sync with the full replace above.
if rebuilt
  Bundler.with_unbundled_env do
    ok = system(RbConfig.ruby, File.join(__dir__, "build_index_v1.rb"))
    abort "build_index_v1.rb failed" unless ok
  end
end
