# The tenant table. Under RLS like every tenant table, but keyed on its own id:
# a connection only sees the company whose id is in app.company_id (record 0001).
class CreateCompanies < ActiveRecord::Migration[8.1]
  def change
    create_table :companies do |t|
      t.string :name, null: false

      t.timestamps
    end

    reversible do |direction|
      direction.up do
        safety_assured do
          execute <<~SQL
            ALTER TABLE companies ENABLE ROW LEVEL SECURITY;
            CREATE POLICY companies_tenant_isolation ON companies
              USING (id = NULLIF(current_setting('app.company_id', true), '')::bigint);
          SQL
        end
      end
      direction.down do
        safety_assured do
          execute <<~SQL
            DROP POLICY companies_tenant_isolation ON companies;
            ALTER TABLE companies DISABLE ROW LEVEL SECURITY;
          SQL
        end
      end
    end
  end
end
