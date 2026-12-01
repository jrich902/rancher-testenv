source "https://rubygems.org"

# State checking: serverspec (the Ruby RSpec/Specinfra tool).
# SSH backend is built into serverspec 2.x (see spec_helper.rb).
gem "serverspec", "~> 2.0"

# Constrain openssl to the version shipped as a default gem in the
# system Ruby (3.2.0). Newer releases also work, but this keeps the
# native extension build simple; libssl-dev is required for either.
gem "openssl", "3.2.0"
