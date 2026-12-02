# frozen_string_literal: true

source "https://rubygems.org"

gemspec

# The newest released robin robin-compat allows, unless ROBIN_PATH names a
# checkout (for development) or ROBIN_VERSION a release (CI's lowest-robin
# job sets it).
if ENV["ROBIN_PATH"]
  gem "robin", path: ENV["ROBIN_PATH"]
elsif ENV["ROBIN_VERSION"]
  gem "robin", ENV["ROBIN_VERSION"]
end

gem "rake"
gem "minitest"
gem "minitest-strict"
gem "minitest-memory", ">= 1.1.1"
gem "rack"
gem "rack-test"
gem "rack-session"
gem "tzinfo"
gem "fugit"
# Sidekiq.redis yields redis-rb clients for apps written for Sidekiq 6.5.
gem "redis", "~> 4.8"
gem "redis-namespace"
# Active Job and Railties: the newest, unless RAILS_VERSION names a release
# line (CI's rails job tests each one from 6.1). Rails before 7.1 counts
# on concurrent-ruby to load Logger, which concurrent-ruby 1.3.5 stopped
# doing, and needs default gems Ruby 3.4 no longer has.
rails = ENV["RAILS_VERSION"]
%w[activejob railties].each { |name| gem name, rails ? "~> #{rails}.0" : ">= 6.1" }
if rails && Gem::Version.new(rails) < Gem::Version.new("7.1")
  gem "concurrent-ruby", "< 1.3.5"
  %w[base64 benchmark bigdecimal mutex_m drb].each { |name| gem name }
end
gem "standard", ">= 1.57"
gem "standard-performance"
gem "rubocop"
gem "rubocop-performance"
gem "rubocop-minitest"
gem "simplecov", ">= 1.3"

platforms :mri do
  gem "mutant-minitest"
end
