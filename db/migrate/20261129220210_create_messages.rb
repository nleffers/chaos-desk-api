# The first child of a tenant table, and the first composite foreign key (record 0001).
# Foreign key checks skip RLS, so a plain ticket_id key would let a company A message point
# at a company B ticket. (company_id, ticket_id) referencing tickets(company_id, id) means the
# ticket must belong to the message's own company.
class CreateMessages < ActiveRecord::Migration[8.1]
  def change
    create_table :messages do |t|
      t.references :company, null: false, foreign_key: true, index: false
      t.bigint :ticket_id, null: false
      t.text :body, null: false

      t.timestamps

      t.index [ :company_id, :ticket_id ]
      t.foreign_key :tickets, column: [ :company_id, :ticket_id ], primary_key: [ :company_id, :id ]
    end

    reversible do |direction|
      direction.up do
        safety_assured do
          execute <<~SQL
            ALTER TABLE messages ENABLE ROW LEVEL SECURITY;
            CREATE POLICY messages_tenant_isolation ON messages
              USING (company_id = NULLIF(current_setting('app.company_id', true), '')::bigint);
          SQL
        end
      end
      direction.down do
        safety_assured do
          execute <<~SQL
            DROP POLICY messages_tenant_isolation ON messages;
            ALTER TABLE messages DISABLE ROW LEVEL SECURITY;
          SQL
        end
      end
    end
  end
end
