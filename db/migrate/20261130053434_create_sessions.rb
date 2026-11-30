# Sign-in sessions (record 0005). Read before any tenant exists: the cookie holds a session's ID,
# and the session row says which company the request belongs to. So this table has no RLS and
# isn't tenant-scoped in the app; record 0001's schema scan allowlists it by name. It holds only
# IDs and metadata, and the cookie's ID is the secret. Outside the current session, sessions are
# reached only through a tenant-scoped user.
class CreateSessions < ActiveRecord::Migration[8.1]
  def change
    create_table :sessions do |t|
      t.bigint :company_id, null: false
      t.bigint :user_id, null: false
      t.string :ip_address
      t.string :user_agent
      # For the idle timeout. Written at most once a minute, not on every request.
      t.datetime :last_seen_at, null: false

      t.timestamps

      t.index [ :company_id, :user_id ]
      # Composite, so a session's company is always its user's company.
      t.foreign_key :users, column: [ :company_id, :user_id ], primary_key: [ :company_id, :id ]
    end
  end
end
