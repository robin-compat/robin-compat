# frozen_string_literal: true

require "uri"

# What the interop scripts share.

# The Redis to use (REDIS_URL), with its database given apart: redis-rb 4
# (Sidekiq 6.5's client) ignores a unix:// URL's ?db=.
REDIS = {
  url: ENV.fetch("REDIS_URL"),
  db: URI.decode_www_form(URI(ENV.fetch("REDIS_URL")).query.to_s).to_h["db"]&.to_i
}.compact.freeze

# An embedded Sidekiq server, configured by the block: Sidekiq 7's
# configure_embed, or for Sidekiq 6.5, which has none, a Launcher on the
# settings it keeps on the module (which the block gets as its config).
# Either way, it has run and stop.
def embedded_sidekiq(&block)
  return Sidekiq.configure_embed(&block) if Sidekiq.respond_to?(:configure_embed)

  require "sidekiq/launcher"
  block.call(Sidekiq)
  Sidekiq::Launcher.new(Sidekiq)
end
