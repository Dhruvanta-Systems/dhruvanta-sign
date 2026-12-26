# frozen_string_literal: true

# == Schema Information
#
# Table name: terms_acceptances
#
#  id          :bigint           not null, primary key
#  accepted_at :datetime         not null
#  version     :string           not null
#  user_id     :bigint           not null
#
# Indexes
#
#  index_terms_acceptances_on_user_id_and_version  (user_id,version) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (user_id => users.id)
#
class TermsAcceptance < ApplicationRecord
  belongs_to :user
end
