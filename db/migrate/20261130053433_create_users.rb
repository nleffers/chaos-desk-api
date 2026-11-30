# Agents, under RLS like every tenant table (record 0001). Email addresses are unique across the
# app, not per company: sign-in goes email, user, company (record 0005). Before a tenant is set,
# users are found only through the sign-in lookup function (api#12), never by reading this table.
class CreateUsers < ActiveRecord::Migration[8.1]
  def change
    create_table :users do |t|
      # No index of its own: the unique (company_id, id) index below starts with company_id.
      t.references :company, null: false, foreign_key: true, index: false
      t.string :email_address, null: false
      t.string :password_digest, null: false
      t.string :role, null: false

      t.timestamps

      t.index :email_address, unique: true
      # Target for composite foreign keys, e.g. sessions (company_id, user_id).
      t.index [ :company_id, :id ], unique: true
      t.check_constraint "role IN ('admin', 'agent')", name: "users_role_valid"
    end

    reversible do |direction|
      direction.up do
        safety_assured do
          execute <<~SQL
            ALTER TABLE users ENABLE ROW LEVEL SECURITY;
            CREATE POLICY users_tenant_isolation ON users
              USING (company_id = NULLIF(current_setting('app.company_id', true), '')::bigint);
          SQL
        end
      end
      direction.down do
        safety_assured do
          execute <<~SQL
            DROP POLICY users_tenant_isolation ON users;
            ALTER TABLE users DISABLE ROW LEVEL SECURITY;
          SQL
        end
      end
    end
  end
end
