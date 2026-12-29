# frozen_string_literal: true

# The accept step's page. The record is for the person who signed in (true_user).
class TermsAcceptancesController < ApplicationController
  skip_authorization_check

  before_action { head :not_found unless TermsOfUse.version }

  def show
    render :show, layout: 'plain'
  end

  def create
    # The terms changed while the page was open: show the new ones.
    return redirect_to terms_acceptance_path(return_to: params[:return_to]) if params[:version] != TermsOfUse.version

    return render :show, layout: 'plain', status: :unprocessable_content if params[:accept] != '1'

    TermsOfUse.accept!(true_user)

    redirect_to safe_return_to(params[:return_to])
  end
end
