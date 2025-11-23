namespace :fund_loads do
  desc "Process fund load attempts from a JSON input file"
  task process: :environment do
    # The default file is 'input.txt' in the project root, or passed via FILE env var
    file_path = ENV["FILE"] || Rails.root.join("input.txt")

    puts "Starting processing for file: #{file_path}..."
    puts "---------------------------------------------------"

    # Call the service
    FundLoaderService.new(file_path).call

    puts "---------------------------------------------------"
    puts "Processing completed."
  end
end
