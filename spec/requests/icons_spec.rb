# frozen_string_literal: true

require 'rails_helper'

# svg_icon renders a partial, so a name without a file is a server error on the page.
RSpec.describe 'Icons' do
  it 'has a file for every icon a page or controller names' do
    names = Rails.root.glob('app/{views,controllers,helpers}/**/*.{erb,rb}').flat_map do |path|
      path.read.scan(/svg_icon\(?\s*'([a-z0-9_]+)'/).flatten
    end

    expect(names.uniq.size).to be > 50
    expect(names.uniq.reject { |name| Rails.root.join("app/views/icons/_#{name}.html.erb").exist? }).to be_empty
  end
end
