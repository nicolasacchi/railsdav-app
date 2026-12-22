if ENV["ADMIN_EMAIL"].present? && ENV["ADMIN_PASSWORD"].present? && ENV["ADMIN_PASSWORD"].length >= 8
  # Seeds run at every container start: once there is an admin, a password or
  # email changed in the app must not be put back.
  unless User.exists?(admin: true)
    admin = User.find_or_initialize_by(email: ENV["ADMIN_EMAIL"])
    admin.update!(
      password: ENV["ADMIN_PASSWORD"],
      password_confirmation: ENV["ADMIN_PASSWORD"],
      admin: true
    )
    puts "Admin user created: #{admin.email} (#{admin.username})"
  end
end
