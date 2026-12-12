# frozen_string_literal: true

# Generates the profile SVG cards (stats, languages, featured repos) using the
# GitHub GraphQL API. Stdlib only, so it runs on any runner without bundler.
#
#   GH_TOKEN=... GH_LOGIN=Yuhribrp ruby .github/scripts/generate.rb dist

require "json"
require "net/http"
require "date"
require "fileutils"
require "cgi"

LOGIN    = ENV.fetch("GH_LOGIN", "Yuhribrp")
TOKEN    = ENV.fetch("GH_TOKEN")
OUT_DIR  = ARGV[0] || "dist"
FEATURED = %w[nvim_configs shopping-cart-challenge Goskfy gamesphere].freeze
# Languages drawn in the Tokyo Night palette; anything else falls back to Linguist's color.
LANG_COLORS = {
  "Ruby" => "#f7768e", "Go" => "#7dcfff", "Rust" => "#ff9e64", "Swift" => "#e0af68",
  "JavaScript" => "#cfc9c2", "TypeScript" => "#7aa2f7", "Lua" => "#bb9af7", "Python" => "#9ece6a",
  "C#" => "#73daca", "Elixir" => "#9d7cd8"
}.freeze
IGNORED_LANGS = %w[HTML CSS SCSS Dockerfile Shell Makefile Procfile].freeze

# Tokyo Night
C = {
  bg: "#1a1b26", bg2: "#16161e", line: "#292e42", fg: "#c0caf5", sub: "#a9b1d6",
  muted: "#565f89", blue: "#7aa2f7", cyan: "#7dcfff", purple: "#bb9af7",
  green: "#9ece6a", orange: "#ff9e64", red: "#f7768e", yellow: "#e0af68", teal: "#73daca"
}.freeze

SANS = "-apple-system,BlinkMacSystemFont,'Segoe UI',Ubuntu,'Helvetica Neue',Arial,sans-serif"
MONO = "'JetBrains Mono','Fira Code',ui-monospace,SFMono-Regular,Menlo,Consolas,monospace"

def graphql(query, variables = {})
  uri = URI("https://api.github.com/graphql")
  req = Net::HTTP::Post.new(uri, "Authorization" => "bearer #{TOKEN}", "Content-Type" => "application/json",
                                 "User-Agent" => "profile-cards")
  req.body = { query:, variables: }.to_json
  res = Net::HTTP.start(uri.host, uri.port, use_ssl: true) { |http| http.request(req) }
  body = JSON.parse(res.body)
  raise "GraphQL error: #{body["errors"] || res.code}" if body["errors"] || !res.is_a?(Net::HTTPSuccess)

  body["data"]
end

# Linguist colors like Ruby (#701516) or Lua (#000080) vanish on a dark card:
# mix them towards white until they reach a readable luminance.
def readable(hex)
  rgb = hex.delete("#").scan(/../).map { _1.to_i(16) }
  lum = ->(c) { ((0.2126 * c[0]) + (0.7152 * c[1]) + (0.0722 * c[2])) / 255 }
  rgb = rgb.map { |v| (v + ((255 - v) * 0.12)).round } while lum.(rgb) < 0.38
  format("#%02x%02x%02x", *rgb)
end

def esc(text) = CGI.escapeHTML(text.to_s)

def fmt(num)
  return "#{(num / 1000.0).round(1)}k" if num >= 10_000

  num.to_s.reverse.scan(/\d{1,3}/).join(",").reverse
end

# ---------------------------------------------------------------- data

profile = graphql(<<~GQL, login: LOGIN)["user"]
  query($login: String!) {
    user(login: $login) {
      createdAt
      repositories(ownerAffiliations: OWNER, isFork: false, first: 100) {
        totalCount
        nodes {
          name description stargazerCount forkCount isPrivate
          primaryLanguage { name color }
          languages(first: 12, orderBy: {field: SIZE, direction: DESC}) { edges { size node { name color } } }
        }
      }
      pullRequests { totalCount }
      contributionsCollection {
        totalCommitContributions totalPullRequestContributions restrictedContributionsCount
        contributionCalendar { totalContributions }
      }
    }
  }
GQL

# Contribution calendar for every year since the account was created (for streaks).
first_year = Date.parse(profile["createdAt"]).year
today      = Date.today
aliases = (first_year..today.year).map do |y|
  from = "#{y}-01-01T00:00:00Z"
  to   = y == today.year ? "#{today}T23:59:59Z" : "#{y}-12-31T23:59:59Z"
  %(y#{y}: contributionsCollection(from: "#{from}", to: "#{to}") {
      contributionCalendar { weeks { contributionDays { date contributionCount } } } })
end
calendars = graphql("query($login: String!) { user(login: $login) { #{aliases.join("\n")} } }", login: LOGIN)["user"]

days = calendars.values
                .flat_map { |c| c["contributionCalendar"]["weeks"].flat_map { |w| w["contributionDays"] } }
                .to_h { |d| [Date.parse(d["date"]), d["contributionCount"]] }

total_all_time = days.values.sum

longest = run = 0
days.keys.sort.each do |date|
  run = days[date].positive? ? run + 1 : 0
  longest = [longest, run].max
end

# Current streak: today may still be empty without breaking the streak.
cursor  = days[today].to_i.positive? ? today : today - 1
current = 0
while days[cursor].to_i.positive?
  current += 1
  cursor -= 1
end

repos  = profile["repositories"]["nodes"]
stars  = repos.sum { |r| r["stargazerCount"] }
contrib = profile["contributionsCollection"]

lang_sizes = Hash.new(0)
lang_color = {}
repos.each do |r|
  r["languages"]["edges"].each do |e|
    name = e["node"]["name"]
    next if IGNORED_LANGS.include?(name)

    lang_sizes[name] += e["size"]
    lang_color[name] ||= LANG_COLORS[name] || readable(e["node"]["color"] || C[:muted])
  end
end

# ---------------------------------------------------------------- svg helpers

def card(width, height, title, body, accent: C[:blue])
  <<~SVG
    <svg xmlns="http://www.w3.org/2000/svg" width="#{width}" height="#{height}" viewBox="0 0 #{width} #{height}" role="img" aria-label="#{esc(title)}">
      <style>
        .t { font-family: #{SANS}; font-size: 16px; font-weight: 600; fill: #{C[:fg]}; }
        .l { font-family: #{SANS}; font-size: 13px; fill: #{C[:sub]}; }
        .v { font-family: #{MONO}; font-size: 14px; font-weight: 700; fill: #{C[:fg]}; }
        .s { font-family: #{SANS}; font-size: 12px; fill: #{C[:muted]}; }
        .in { opacity: 0; animation: in .6s ease-out forwards; }
        @keyframes in { from { opacity: 0; transform: translateY(6px); } to { opacity: 1; transform: none; } }
        @keyframes grow { from { stroke-dashoffset: var(--len); } }
        @keyframes bar { from { transform: scaleX(0); } }
      </style>
      <defs>
        <linearGradient id="accent" x1="0" x2="1">
          <stop offset="0" stop-color="#{accent}"/><stop offset="1" stop-color="#{C[:purple]}"/>
        </linearGradient>
      </defs>
      <rect x=".5" y=".5" width="#{width - 1}" height="#{height - 1}" rx="12" fill="#{C[:bg]}" stroke="#{C[:line]}"/>
      <rect x="24" y="0.5" width="48" height="2" rx="1" fill="url(#accent)"/>
      <text x="24" y="38" class="t">#{esc(title)}</text>
    #{body}
    </svg>
  SVG
end

def stats_svg(rows, current, longest)
  list = rows.each_with_index.map do |(label, value, color), i|
    y = 72 + (i * 24)
    <<~ROW
      <g class="in" style="animation-delay:#{150 + (i * 90)}ms">
        <rect x="24" y="#{y - 9}" width="8" height="8" rx="2" fill="#{color}"/>
        <text x="42" y="#{y}" class="l">#{esc(label)}</text>
        <text x="262" y="#{y}" class="v" text-anchor="end">#{esc(value)}</text>
      </g>
    ROW
  end.join

  r = 52
  len = (2 * Math::PI * r).round(2)
  progress = longest.zero? ? 0 : [current.to_f / longest, 1].min
  ring = <<~RING
    <g transform="translate(392 116)">
      <circle r="#{r}" fill="none" stroke="#{C[:line]}" stroke-width="7"/>
      <circle r="#{r}" fill="none" stroke="url(#accent)" stroke-width="7" stroke-linecap="round"
              transform="rotate(-90)" stroke-dasharray="#{len}" stroke-dashoffset="#{(len * (1 - progress)).round(2)}"
              style="--len:#{len};animation:grow 1.2s ease-out"/>
      <text y="6" text-anchor="middle" style="font-family:#{MONO};font-size:30px;font-weight:700;fill:#{C[:fg]}">#{current}</text>
      <text y="28" text-anchor="middle" class="s">day streak</text>
      <text y="#{r + 30}" text-anchor="middle" class="s">longest · #{longest} days</text>
    </g>
  RING

  card(495, 220, "GitHub Activity", list + ring)
end

def langs_svg(sizes, colors, top: 6)
  total = sizes.values.sum.to_f
  langs = sizes.sort_by { -_2 }.first(top)
  shown = langs.sum { _2 }
  langs << ["Other", total - shown] if total - shown > total * 0.005
  width = 447.0

  x = 24.0
  segments = langs.map do |name, size|
    w = (size / total) * width
    seg = %(<rect x="#{x.round(2)}" y="58" width="#{w.round(2)}" height="10" fill="#{colors[name] || C[:muted]}"/>)
    x += w
    seg
  end.join

  legend = langs.each_with_index.map do |(name, size), i|
    col, row = i.divmod(4)
    lx = 24 + (col * 230)
    ly = 104 + (row * 28)
    <<~ITEM
      <g class="in" style="animation-delay:#{200 + (i * 80)}ms">
        <circle cx="#{lx + 5}" cy="#{ly - 4}" r="5" fill="#{colors[name] || C[:muted]}"/>
        <text x="#{lx + 18}" y="#{ly}" class="l">#{esc(name)}</text>
        <text x="#{lx + 200}" y="#{ly}" class="v" text-anchor="end" style="font-size:12px;fill:#{C[:muted]}">#{format("%.1f", size / total * 100)}%</text>
      </g>
    ITEM
  end.join

  body = <<~BODY
    <clipPath id="bar"><rect x="24" y="58" width="#{width}" height="10" rx="5"/></clipPath>
    <g clip-path="url(#bar)"><g style="transform-origin:24px 0;animation:bar 1s ease-out">#{segments}</g></g>
    #{legend}
  BODY
  card(495, 220, "Most Used Languages", body)
end

def wrap(text, max)
  text.split.each_with_object([""]) do |word, lines|
    (lines.last + " " + word).strip.length > max ? lines << word : lines[-1] = (lines.last + " " + word).strip
  end
end

def repo_svg(repo)
  lines = wrap(repo["description"] || "No description provided.", 58)
  lines = lines.first(2).tap { |l| l[-1] = "#{l[-1].sub(/[.,;:]?$/, "")}…" } if lines.size > 2
  desc = lines.each_with_index.map { |l, i| %(<text x="24" y="#{70 + (i * 19)}" class="l">#{esc(l)}</text>) }.join

  lang = repo["primaryLanguage"]
  meta = +""
  if lang
    meta << %(<circle cx="29" cy="122" r="5" fill="#{LANG_COLORS[lang["name"]] || readable(lang["color"] || C[:muted])}"/>)
    meta << %(<text x="40" y="126" class="s">#{esc(lang["name"])}</text>)
  end
  if repo["stargazerCount"].positive?
    meta << %(<text x="376" y="126" class="s" text-anchor="end" style="fill:#{C[:yellow]}">★ #{repo["stargazerCount"]}</text>)
  end

  icon = %(<path transform="translate(24 21) scale(1.0)" fill="#{C[:muted]}" d="M2 2.5A2.5 2.5 0 0 1 4.5 0h8.75a.75.75 0 0 1 .75.75v12.5a.75.75 0 0 1-.75.75h-2.5a.75.75 0 0 1 0-1.5h1.75v-2h-8a1 1 0 0 0-.714 1.7.75.75 0 1 1-1.072 1.05A2.495 2.495 0 0 1 2 11.5Zm10.5-1h-8a1 1 0 0 0-1 1v6.708A2.486 2.486 0 0 1 4.5 9h8ZM5 12.25a.25.25 0 0 1 .25-.25h3.5a.25.25 0 0 1 .25.25v3.25a.25.25 0 0 1-.4.2l-1.45-1.087a.25.25 0 0 0-.3 0L5.4 15.7a.25.25 0 0 1-.4-.2Z"/>)

  svg = card(400, 148, repo["name"], desc + meta)
  # Title sits next to the repo icon.
  svg.sub(%(<text x="24" y="38" class="t">), %(#{icon}<text x="48" y="34" class="t" style="fill:#{C[:blue]}">))
     .sub(%(<rect x="24" y="0.5" width="48"), %(<rect x="24" y="0.5" width="0"))
end

# ---------------------------------------------------------------- write

FileUtils.mkdir_p(OUT_DIR)

rows = [
  ["Total contributions", fmt(total_all_time), C[:blue]],
  ["Contributions this year", fmt(contrib["contributionCalendar"]["totalContributions"]), C[:cyan]],
  ["Commits this year", fmt(contrib["totalCommitContributions"]), C[:green]],
  ["Pull requests", fmt(profile["pullRequests"]["totalCount"]), C[:purple]],
  ["Repositories", fmt(profile["repositories"]["totalCount"]), C[:orange]],
  ["Stars earned", fmt(stars), C[:yellow]]
]

File.write(File.join(OUT_DIR, "stats.svg"), stats_svg(rows, current, longest))
File.write(File.join(OUT_DIR, "languages.svg"), langs_svg(lang_sizes, lang_color))

FEATURED.each do |name|
  repo = repos.find { |r| r["name"] == name && !r["isPrivate"] }
  next warn("featured repo not found: #{name}") unless repo

  File.write(File.join(OUT_DIR, "repo-#{name}.svg"), repo_svg(repo))
end

puts "streak #{current}/#{longest}, #{total_all_time} contributions, #{lang_sizes.size} languages → #{OUT_DIR}/"
