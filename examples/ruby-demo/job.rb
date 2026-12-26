#!/usr/bin/env ruby
# frozen_string_literal: true

$stdout.sync = true

puts "[job] Starting sync (pid=#{Process.pid}, ruby=#{RUBY_VERSION})"

steps = [
  "Fetching records",
  "Validating payload",
  "Writing results"
]

steps.each_with_index do |label, idx|
  sleep 0.5
  puts "[job] [#{idx + 1}/#{steps.length}] #{label}... ok"
end

if ARGV.include?("--fail")
  warn "[job] ERROR: simulated failure (--fail)"
  exit 1
end

puts "[job] Completed cleanly."
exit 0
