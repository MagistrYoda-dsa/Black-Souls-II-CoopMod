# encoding: utf-8
begin
  target = "Data/Scripts.rvdata2"
  if FileTest.exist?("CoopMod/target_scripts.txt")
    t = File.open("CoopMod/target_scripts.txt", "rb") { |f| f.read }.to_s
    t = t[3..-1] if t.size >= 3 && t[0, 3].unpack("CCC") == [0xEF, 0xBB, 0xBF]
    t = t.strip.tr("\\", "/")
    target = t if !t.empty? && t.downcase != "coopmod/loader.rvdata2"
  end
  raw_list = load_data(target)
  $RGSS_SCRIPTS = []
  main_entry = nil
  raw_list.each_with_index do |entry, idx|
    sid, sname, scomp = entry[0], entry[1], entry[2]
    nm = sname.to_s.dup
    nm.force_encoding("UTF-8") rescue nil
    next if nm == "CoopMod_Loader"
    src = Zlib::Inflate.inflate(scomp)
    src.force_encoding("UTF-8")
    $RGSS_SCRIPTS.push([sid, nm, scomp, src])
    if nm == "Main" || (idx == raw_list.size - 1 && main_entry.nil?)
      main_entry = [nm, src]
    else
      eval(src, TOPLEVEL_BINDING, nm, 1)
    end
  end
  if FileTest.directory?("CoopMod")
    Dir.glob("CoopMod/*.rb").sort.each do |coop_file|
      code = File.open(coop_file, "rb") { |f| f.read }
      code = code[3..-1] if code.size >= 3 && code[0, 3].unpack("CCC") == [0xEF, 0xBB, 0xBF]
      code.force_encoding("UTF-8")
      eval(code, TOPLEVEL_BINDING, coop_file, 1)
    end
    Coop.log("CoopLoader booted v#{Coop::VERSION} scripts=#{raw_list.size} (#{target})") if defined?(Coop) && Coop.respond_to?(:log)
  end
  eval(main_entry[1], TOPLEVEL_BINDING, main_entry[0], 1) if main_entry
rescue Exception => e
  msg = "CoopMod Loader Error: #{e.class}: #{e.message}\n#{(e.backtrace || [])[0,12].join("\n")}"
  File.open("CoopMod/coop_error.txt", "wb") { |f| f.write(msg) } rescue nil
  msgbox(msg[0, 800])
  raise
end
