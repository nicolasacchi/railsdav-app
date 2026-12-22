if ENV["ADMIN_EMAIL"].present? && ENV["ADMIN_PASSWORD"].present? && ENV["ADMIN_PASSWORD"].length >= 8
  admin = User.find_or_initialize_by(email: ENV["ADMIN_EMAIL"])
  # Seeds run at every container start, and a new digest of the same password
  # would sign the admin out each time.
  unless admin.authenticate(ENV["ADMIN_PASSWORD"])
    admin.assign_attributes(
      password: ENV["ADMIN_PASSWORD"],
      password_confirmation: ENV["ADMIN_PASSWORD"]
    )
  end
  admin.save!
  admin.update!(admin: true)
  puts "Admin user created: #{admin.email} (#{admin.username})"
end
