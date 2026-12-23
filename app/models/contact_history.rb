# Who is changing contacts at the moment, and how. ContactVersioning writes it
# next to every card it keeps.
class ContactHistory < ActiveSupport::CurrentAttributes
  SOURCES = %w[web dav import merge server restore].freeze

  attribute :source, :user, :operation

  # What the block changes is noted under +source+. Nested in another one, the
  # user and the operation stay those of the outer block unless given.
  def track(source:, user: nil, operation: nil, &block)
    set(source: source, user: user || self.user, operation: operation || self.operation, &block)
  end
end
