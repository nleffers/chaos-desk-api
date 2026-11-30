# Not tenant-scoped and not under RLS (record 0005): see the create_sessions migration.
class Session < ApplicationRecord
  belongs_to :user, foreign_key: [ :company_id, :user_id ], primary_key: [ :company_id, :id ], inverse_of: :sessions
end
