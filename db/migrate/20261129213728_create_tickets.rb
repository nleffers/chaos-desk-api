# The first tenant table. Empty for now; it exists so RLS, the checkout callback
# and the ticket list (api#16) have something to act on (record 0001).
class CreateTickets < ActiveRecord::Migration[8.1]
  def change
    create_table :tickets do |t|
      # No index of its own: the unique (company_id, id) index below starts with company_id.
      t.references :company, null: false, foreign_key: true, index: false
      t.string :subject, null: false

      t.timestamps

      # Target for composite foreign keys from future child tables, e.g. messages
      # referencing tickets(company_id, id), so a child can't point at another company's ticket.
      t.index [ :company_id, :id ], unique: true
    end

    reversible do |direction|
      direction.up do
        safety_assured do
          execute <<~SQL
            ALTER TABLE tickets ENABLE ROW LEVEL SECURITY;
            CREATE POLICY tickets_tenant_isolation ON tickets
              USING (company_id = NULLIF(current_setting('app.company_id', true), '')::bigint);
          SQL
        end
      end
      direction.down do
        safety_assured do
          execute <<~SQL
            DROP POLICY tickets_tenant_isolation ON tickets;
            ALTER TABLE tickets DISABLE ROW LEVEL SECURITY;
          SQL
        end
      end
    end
  end
end
