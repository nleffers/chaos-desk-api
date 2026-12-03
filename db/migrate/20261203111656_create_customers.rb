# The people who email a company's support address (api#50). Under RLS like every tenant table
# (record 0001). An email address is unique within a company, not across the app: the same person
# can write to two companies and be a customer of each.
class CreateCustomers < ActiveRecord::Migration[8.1]
  def change
    create_table :customers do |t|
      # No index of its own: the unique indexes below start with company_id.
      t.references :company, null: false, foreign_key: true, index: false
      t.string :email_address, null: false
      # Optional: an email's sender doesn't always give a name.
      t.string :name

      t.timestamps

      t.index [ :company_id, :email_address ], unique: true
      # Target for composite foreign keys, e.g. tickets (company_id, customer_id).
      t.index [ :company_id, :id ], unique: true
    end

    reversible do |direction|
      direction.up do
        safety_assured do
          execute <<~SQL
            ALTER TABLE customers ENABLE ROW LEVEL SECURITY;
            CREATE POLICY customers_tenant_isolation ON customers
              USING (company_id = NULLIF(current_setting('app.company_id', true), '')::bigint);
          SQL
        end
      end
      direction.down do
        safety_assured do
          execute <<~SQL
            DROP POLICY customers_tenant_isolation ON customers;
            ALTER TABLE customers DISABLE ROW LEVEL SECURITY;
          SQL
        end
      end
    end
  end
end
