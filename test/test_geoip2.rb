require "helper"

class GeoIP2Test < Test::Unit::TestCase
  data do
    hash = {}
    mmdb_test_data_dir.each_child do |entry|
      next unless entry.extname == ".mmdb"
      # GeoIP2-City-Test-Invalid-Node-Count.mmdb causes SEGV
      next if /invalid/i =~ entry.basename.to_s
      hash[entry.basename.to_s] = entry.to_s
    end
    hash
  end
  test "open all files" do |filename|
    assert_nothing_raised do
      db = GeoIP2::Database.new(filename)
      db.close
    end
  end

  sub_test_case "lifetime safety" do
    def city_db
      GeoIP2::Database.new(mmdb_test_data("GeoIP2-City-Test.mmdb"))
    end

    test "using a result after the database is closed raises, not crashes" do
      db = city_db
      result = db.lookup("81.2.69.142")
      db.close
      assert_raise(GeoIP2::Error) { result.to_h }
      assert_raise(GeoIP2::Error) { result.get_value("city", "names", "en") }
    end

    test "lookup after the database is closed raises, not crashes" do
      db = city_db
      db.close
      assert_raise(GeoIP2::Error.new("the database is closed")) { db.lookup("81.2.69.142") }
    end

    test "result keeps its database alive across GC" do
      result = nil
      1.times do
        db = city_db
        result = db.lookup("81.2.69.142")
      end
      GC.start
      GC.start
      # The database is unreferenced by user code but must not be collected
      # while a lookup result derived from it is still alive.
      assert_equal("London", result.get_value("city", "names", "en"))
    end
  end

  sub_test_case "reopening a database" do
    test "open_mmdb can be called again and stays usable" do
      path = mmdb_test_data("GeoIP2-City-Test.mmdb")
      db = GeoIP2::Database.new(path)
      10.times { db.open_mmdb(path) }
      assert_equal("London", db.lookup("81.2.69.142").get_value("city", "names", "en"))
      db.close
    end
  end

  sub_test_case "failing to open a database" do
    setup do
      @path = mmdb_test_data("GeoIP2-City-Test.mmdb")
      @invalid_path = mmdb_test_data("GeoIP2-City-Test-Invalid-Node-Count.mmdb")
    end

    test "lookup after a failed open_mmdb raises, not crashes" do
      db = GeoIP2::Database.new(@path)
      assert_raise(GeoIP2::Error) { db.open_mmdb(@invalid_path) }
      assert_raise(GeoIP2::Error.new("the database is closed")) { db.lookup("81.2.69.142") }
    end

    # Both files occupy the same number of pages, so the second one is likely
    # to be mapped at the address that the failed open has released.
    test "a failed open does not unmap a database opened afterwards" do
      assert_raise(GeoIP2::Error) { GeoIP2::Database.new(@invalid_path) }
      db = GeoIP2::Database.new(@path)
      GC.start
      assert_equal("London", db.lookup("81.2.69.142").get_value("city", "names", "en"))
      db.close
    end
  end

  sub_test_case "uint128 decoding" do
    # The decoder test database stores 2**120 in the "uint128" field; its low
    # 64 bits are zero, so a truncating decode would wrongly return 0.
    test "a uint128 larger than 2**64 is returned without truncation" do
      db = GeoIP2::Database.new(mmdb_test_data("MaxMind-DB-test-decoder.mmdb"))
      assert_equal(2**120, db.lookup("1.1.1.1").get_value("uint128"))
      db.close
    end
  end

  sub_test_case "uint64 decoding" do
    # The decoder test database stores 2**60 in the "uint64" field; its low
    # 32 bits are zero, so a truncating decode would wrongly return 0.
    test "a uint64 larger than 2**32 is returned without truncation" do
      db = GeoIP2::Database.new(mmdb_test_data("MaxMind-DB-test-decoder.mmdb"))
      result = db.lookup("1.1.1.1")
      assert_equal([2**60, 2**60],
                   [result.get_value("uint64"), result.to_h["uint64"]])
      db.close
    end
  end

  sub_test_case "get_value with invalid keys" do
    setup do
      @db = GeoIP2::Database.new(mmdb_test_data("GeoIP2-City-Test.mmdb"))
      @result = @db.lookup("81.2.69.142")
    end

    teardown do
      @db.close
    end

    test "a String key with an embedded NUL raises ArgumentError" do
      assert_raise(ArgumentError) { @result.get_value("city", "na\x00me") }
    end

    test "a non-String / non-Symbol key raises" do
      assert_raise(TypeError) { @result.get_value("city", 123) }
    end

    test "raising on an invalid key does not affect later lookups" do
      assert_raise(ArgumentError) { @result.get_value("bad\x00key") }
      assert_equal("London", @result.get_value("city", "names", "en"))
    end
  end

  sub_test_case "city" do
    setup do
      @db = GeoIP2::Database.new(mmdb_test_data("GeoIP2-City-Test.mmdb"))
    end

    teardown do
      @db.close
    end

    sub_test_case "with String arguments" do
      data do
        random_ip_data("::81.2.69.142/127")
      end
      test "London" do |ip|
        result = @db.lookup(ip)
        expected = {
          city_name: "London",
          city_geoname_id: 2643743,
          continent_code: "EU",
        }
        actual = {
          city_name: result.get_value("city", "names", "en"),
          city_geoname_id: result.get_value("city", "geoname_id"),
          continent_code: result.get_value("continent", "code"),
        }
        assert_equal(expected, actual)
      end

      test "city.names is a Hash" do
        result = @db.lookup("81.2.69.142")
        assert_instance_of(Hash, result.get_value("city", "names"))
      end

      test "subdivisions is an Array" do
        result = @db.lookup("81.2.69.142")
        assert_instance_of(Array, result.get_value("subdivisions"))
      end

      data do
        random_ip_data("127.0.0.0/24")
          .merge(random_ip_data("192.168.0.0/24"))
      end
      test "cannot find IPv4 private address" do |ip|
        assert_nil(@db.lookup(ip))
      end
    end

    sub_test_case "with Symbol arguments" do
      data do
        random_ip_data("::81.2.69.142/127")
      end
      test "London" do |ip|
        result = @db.lookup(ip)
        expected = {
          city_name: "London",
          city_geoname_id: 2643743,
          continent_code: "EU",
        }
        actual = {
          city_name: result.get_value(:city, :names, :en),
          city_geoname_id: result.get_value(:city, :geoname_id),
          continent_code: result.get_value(:continent, :code),
        }
        assert_equal(expected, actual)
      end

      test "city.names is a Hash" do
        result = @db.lookup("81.2.69.142")
        assert_instance_of(Hash, result.get_value(:city, :names))
      end

      test "subdivisions is an Array" do
        result = @db.lookup("81.2.69.142")
        assert_instance_of(Array, result.get_value(:subdivisions))
      end

      data do
        random_ip_data("127.0.0.0/24")
          .merge(random_ip_data("192.168.0.0/24"))
      end
      test "cannot find IPv4 private address" do |ip|
        assert_nil(@db.lookup(ip))
      end
    end
  end

  sub_test_case "anonymous" do
    setup do
      @db = GeoIP2::Database.new(mmdb_test_data("GeoIP2-Anonymous-IP-Test.mmdb"))
    end

    teardown do
      @db.close
    end

    data do
      random_ip_data("::1.2.0.0/112", 10)
    end
    test "vpn" do |ip|
      result = @db.lookup(ip)
      expected = {
        "is_anonymous" => true,
        "is_anonymous_vpn" => true
      }
      assert_equal(expected, result.to_h)
      assert_equal(112, result.netmask)
    end

    data do
      random_ip_data("::65.0.0.0/109", 10)
    end
    test "tor" do |ip|
      result = @db.lookup(ip)
      expected = {
        "is_anonymous" => true,
        "is_tor_exit_node" => true
      }
      assert_equal(expected, result.to_h)
      assert_equal(109, result.netmask)
    end
  end

  sub_test_case "with symbolize_keys" do
    setup do
      @db = GeoIP2::Database.new(mmdb_test_data("GeoIP2-City-Test.mmdb"), symbolize_keys: true)
    end

    teardown do
      @db.close
    end

    data do
      random_ip_data("::81.2.69.142/127")
    end

    test "London" do |ip|
      result = @db.lookup(ip).to_h
      expected = {
        geoname_id: 2643743,
        names: {
         de: "London",
         en: "London",
         es: "Londres",
         fr: "Londres",
         ja: "ロンドン",
         "pt-BR": "Londres",
         ru: "Лондон"
        }
      }
      assert_equal(expected, result[:city])
    end

    test "get_value still works with string-keys" do
      result = @db.lookup("81.2.69.142")
      assert_instance_of(Hash, result.get_value("city", "names"))
    end

    test "get_value still works with symbol-keys" do
      result = @db.lookup("81.2.69.142")
      assert_instance_of(Hash, result.get_value(:city, :names))
    end
  end

  sub_test_case "connection type" do
    setup do
      @db = GeoIP2::Database.new(mmdb_test_data("GeoIP2-Connection-Type-Test.mmdb"))
    end

    teardown do
      @db.close
    end

    data do
      random_ip_data("::1.0.1.0/120")
        .merge(random_ip_data("::96.1.0.0/112"))
    end
    test "Cable/DSL" do |ip|
      result = @db.lookup(ip)
      expected = { "connection_type" => "Cable/DSL" }
      assert_equal(expected, result.to_h)
    end

    data do
      random_ip_data("::1.0.32.0/115", 10)
        .merge(random_ip_data("::1.0.128.0/113"))
    end
    test "Dialup" do |ip|
      result = @db.lookup(ip)
      expected = { "connection_type" => "Dialup" }
      assert_equal(expected, result.to_h)
    end

    data do
      random_ip_data("::207.179.48.0/116")
        .merge(random_ip_data("::108.96.0.0/107"))
    end
    test "Cellular" do |ip|
      result = @db.lookup(ip)
      expected = { "connection_type" => "Cellular" }
      assert_equal(expected, result.to_h)
    end
  end

  sub_test_case "Country" do
    setup do
      @db = GeoIP2::Database.new(mmdb_test_data("GeoIP2-Country-Test.mmdb"))
    end

    teardown do
      @db.close
    end

    sub_test_case "with String arguments" do
      data do
        random_ip_data("2001:218::/32")
          .merge(random_ip_data("2001:240::/32"))
      end
      test "Japan" do |ip|
        result = @db.lookup(ip)
        expected = {
          continent_code: "AS",
          country_iso_code: "JP",
          country_name_en: "Japan"
        }
        actual = {
          continent_code: result.get_value("continent", "code"),
          country_iso_code: result.get_value("country", "iso_code"),
          country_name_en: result.get_value("country", "names", "en")
        }
        assert_equal(expected, actual)
      end

      data do
        random_ip_data("::89.160.20.128/121")
      end
      test "Sweden" do |ip|
        result = @db.lookup(ip)
        expected = {
          continent_code: "EU",
          country_iso_code: "SE",
          country_name_en: "Sweden"
        }
        actual = {
          continent_code: result.get_value("continent", "code"),
          country_iso_code: result.get_value("country", "iso_code"),
          country_name_en: result.get_value("country", "names", "en")
        }
        assert_equal(expected, actual)
      end
    end

    sub_test_case "with Symbol arguments" do
      data do
        random_ip_data("2001:218::/32")
          .merge(random_ip_data("2001:240::/32"))
      end
      test "Japan" do |ip|
        result = @db.lookup(ip)
        expected = {
          continent_code: "AS",
          country_iso_code: "JP",
          country_name_en: "Japan"
        }
        actual = {
          continent_code: result.get_value(:continent, :code),
          country_iso_code: result.get_value(:country, :iso_code),
          country_name_en: result.get_value(:country, :names, :en)
        }
        assert_equal(expected, actual)
      end

      data do
        random_ip_data("::89.160.20.128/121")
      end
      test "Sweden" do |ip|
        result = @db.lookup(ip)
        expected = {
          continent_code: "EU",
          country_iso_code: "SE",
          country_name_en: "Sweden"
        }
        actual = {
          continent_code: result.get_value(:continent, :code),
          country_iso_code: result.get_value(:country, :iso_code),
          country_name_en: result.get_value(:country, :names, :en)
        }
        assert_equal(expected, actual)
      end
    end
  end
end
