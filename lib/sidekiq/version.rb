# frozen_string_literal: true

module Sidekiq
  # The Sidekiq version whose interface this matches, and its major
  # version, which gems and apps check (Sidekiq::MAJOR >= 8, say).
  VERSION = "8.1.0"
  MAJOR = 8

  def self.gem_version = Gem::Version.new(VERSION)
end
