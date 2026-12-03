# Gives every existing company a handle made from its name: lowercase, runs of anything other than
# a-z and 0-9 become one hyphen, no hyphen at either end, at most 40 characters. A name that gives
# fewer than 2 characters, or a handle another company already got, falls back to company-<id>.
# New companies get theirs at sign-up instead. Runs as the owner role, which RLS doesn't apply to,
# so it sees every company. Outside a transaction, as strong_migrations asks for backfills.
class BackfillCompanyHandles < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    # strong_migrations can't see inside execute. Safe: an UPDATE of the few existing companies,
    # outside a transaction, touching only the new, unused column.
    safety_assured do
      execute <<~SQL
        WITH derived AS (
          SELECT id,
                 trim(both '-' from left(trim(both '-' from regexp_replace(lower(name), '[^a-z0-9]+', '-', 'g')), 40)) AS base
          FROM companies
          WHERE handle IS NULL
        ),
        ranked AS (
          SELECT id, base, row_number() OVER (PARTITION BY base ORDER BY id) AS position
          FROM derived
        )
        UPDATE companies
        SET handle = CASE WHEN length(ranked.base) < 2 OR ranked.position > 1 THEN 'company-' || companies.id ELSE ranked.base END
        FROM ranked
        WHERE companies.id = ranked.id
      SQL
    end
  end

  def down
    # Nothing to undo: rolling back the previous migration drops the column.
  end
end
