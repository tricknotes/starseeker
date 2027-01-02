class StarsController < ApplicationController
  rescue_from Octokit::NotFound do
    # public/404.html cannot be used here: it is styled inline, which the
    # content security policy of the application's own responses blocks.
    render :not_found, status: :not_found, formats: :html
  end

  def index
    @user = User.find_or_fetch_by_username(params[:username])
    @star_events = @user.recent_star_events
  end
end
