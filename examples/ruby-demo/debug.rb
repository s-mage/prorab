#!/usr/bin/env ruby
# frozen_string_literal: true

$stdout.sync = true

use_rdbg = RUBY_VERSION >= "3.1" && begin
  require "debug"
  true
rescue LoadError
  false
end

def calculate_total(items)
  items.sum { |item| item[:price] * item[:qty] }
end

order = {
  id: 1042,
  customer: "Ada",
  items: [
    { name: "Hard hat", price: 24, qty: 2 },
    { name: "Work gloves", price: 12, qty: 3 }
  ]
}

puts "[debug] Processing order ##{order[:id]} for #{order[:customer]} (pid=#{Process.pid}, ruby=#{RUBY_VERSION})"
total = calculate_total(order[:items])

if use_rdbg
  puts "[debug] Pausing in debugger — inspect `order` or `total`, then type `c` to continue."
  debugger
else
  puts "[debug] Pausing in binding.irb — inspect `order` or `total`, then type `exit` to continue."
  binding.irb
end

puts "[debug] Resumed! Order ##{order[:id]} total = $#{total}"
puts "[debug] Done."
