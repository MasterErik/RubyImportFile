# frozen_string_literal: true

class FundLoaderService
  BATCH_SIZE = 1000 # Number of records to process in one SQL call
  AMOUNT_FIELD_NAME = 'load_amount'

  def initialize(file_path)
    @file_path = file_path
  end

  def call
    unless File.exist?(@file_path)
      puts JSON.generate({ error: "File not found: #{@file_path}" })
      return
    end

    batch = []

    # Read file line by line to be memory efficient
    File.foreach(@file_path) do |line|
      next if line.strip.empty?

      # Clean the line from whitespace and newlines (\n)
      line.strip!
      try_process_line(line, batch)

      # If the batch is full, send it to DB
      if batch.size >= BATCH_SIZE
        process_batch(batch)
        batch.clear
      end
    end

    # Process remaining records
    process_batch(batch) if batch.any?
  rescue StandardError => e
    puts JSON.generate({ error: "Unexpected error: #{e.message}" })
  end

  private

  def try_process_line(line, batch)
    # Validate JSON format before adding to batch
    json_obj = JSON.parse(line)

    # We check the 'amount' field and clear it of non-numeric characters (e.g. "USD", "€")
    if json_obj.key?(AMOUNT_FIELD_NAME) && json_obj[AMOUNT_FIELD_NAME].is_a?(String)
      # Use a regular expression to keep only the digits and decimal point
      json_obj[AMOUNT_FIELD_NAME] = json_obj[AMOUNT_FIELD_NAME].gsub(/[^0-9.]/, "").to_f
    end

    batch << json_obj
  rescue JSON::ParserError
    # Output error for invalid lines immediately
    puts JSON.generate({
                         id: nil,
                         accepted: false,
                         reason: "Invalid JSON format in input file"
                       })
  end

  def process_batch(batch)
    # Convert an array of hashes to JSON string for a PostgresSQL function
    json_payload = batch.to_json

    # Call the stored procedure
    # We use quote to safely escape the JSON string for SQL
    sql = "SELECT out_load_id, out_status FROM process_fund_loads(#{ActiveRecord::Base.connection.quote(json_payload)}::jsonb)"

    results = ActiveRecord::Base.connection.exec_query(sql)

    # Output results to STDOUT
    results.each do |row|
      # Find the original record to preserve a format (e.g., string IDs)
      original_record = find_original_record(batch, row["out_load_id"])

      response = {
        # Use ID from the original record if available to match an input string format, else DB value
        id: original_record ? original_record["id"] : row["out_load_id"].to_s,
        customer_id: original_record ? original_record["customer_id"] : nil,
        accepted: row["out_status"] == "accepted"
      }

      # Add reason only if declined (cleaner output)
      unless response[:accepted]
        response[:reason] = row["out_status"]
      end

      puts JSON.generate(response)
    end
  end

  # Helper to find the original record from the batch
  def find_original_record(batch, db_load_id)
    # db_load_id is Integer/BigInt, input 'id' is String. Convert both to string for comparison.
    batch.find { |r| r["id"].to_s == db_load_id.to_s }
  end
end
