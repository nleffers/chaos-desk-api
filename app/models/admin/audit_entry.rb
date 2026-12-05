# One row of the audit log (api#61; record 0001): who ran which console command, for which
# company, and when. Written through the admin pool, which may only insert here; nothing updates
# or deletes a row.
module Admin
  class AuditEntry < AdminRecord
    self.table_name = "audit_logs"

    def readonly? = persisted?
  end
end
