# frozen_string_literal: true

# A pending invitation was unique per email across the whole instance, so one account's
# invitation to an address blocked (or, when replaced, deleted) another account's.
# It is now unique per account and email.
#
# Rolling back restores the instance-wide index, which cannot hold two pending
# invitations for one address: down keeps the oldest pending invitation per address and
# removes the others (an invitation can simply be sent again).
class ScopePendingAccountInvitationIndexToAccount < ActiveRecord::Migration[8.1]
  def up
    execute "SET LOCAL lock_timeout = '5s'"

    remove_index :account_invitations, name: 'index_account_invitations_on_email_pending'
    add_index :account_invitations, %i[account_id email], unique: true, where: 'accepted_at IS NULL',
                                                          name: 'index_account_invitations_on_account_id_and_email_pending'
    add_index :account_invitations, :email
  end

  def down
    execute "SET LOCAL lock_timeout = '5s'"

    execute <<~SQL.squish
      DELETE FROM account_invitations a USING account_invitations b
      WHERE a.accepted_at IS NULL AND b.accepted_at IS NULL AND a.email = b.email AND a.id > b.id
    SQL

    remove_index :account_invitations, :email
    remove_index :account_invitations, name: 'index_account_invitations_on_account_id_and_email_pending'
    add_index :account_invitations, :email, unique: true, where: 'accepted_at IS NULL',
                                            name: 'index_account_invitations_on_email_pending'
  end
end
