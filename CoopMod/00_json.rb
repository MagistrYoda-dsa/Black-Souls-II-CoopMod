# encoding: utf-8
#==============================================================================
# ■ CoopMod/00_json.rb — Конфиг, логгер, чистый JSON-парсер (Ruby 1.9.2) и ввод
#==============================================================================

module Coop
  VERSION = "1.0.9"
  DEFAULT_PORT = 24816
  REMOTE_ACTOR_HOST = 191  # слот гостя (P2) на стороне Хоста
  REMOTE_ACTOR_CLIENT = 190 # слот гостя (P1) на стороне Клиента

  module Log
    LOG_PATH = "CoopMod/coop.log"
    @initialized = false

    def self.init
      return if @initialized
      @initialized = true
      File.delete("CoopMod/coop_error.txt") if File.exist?("CoopMod/coop_error.txt")
      File.open(LOG_PATH, "wb") do |f|
        f.write("=== CoopMod v#{Coop::VERSION} started at #{Time.now} ===\r\n")
      end
    rescue Exception
    end

    def self.write(msg)
      init unless @initialized
      line = "[#{Time.now.strftime('%H:%M:%S')}] #{msg}\r\n"
      File.open(LOG_PATH, "ab") { |f| f.write(line) }
    rescue Exception
    end
  end

  def self.log(msg)
    Log.write(msg)
  end

  module Config
    PATH = "CoopMod/config.txt"
    DEFAULTS = {
      "nick" => "Игрок",
      "host_ip" => "127.0.0.1",
      "port" => Coop::DEFAULT_PORT.to_s,
      "auto_join_battle" => "1",
      "sync_sen" => "1",
      "show_hud" => "1",
      "show_toasts" => "1",
      "pvp_enabled" => "0",
      "sync_dialogues" => "1"
    }
    @data = nil

    def self.data
      load unless @data
      @data
    end

    def self.load
      @data = DEFAULTS.dup
      if FileTest.exist?(PATH)
        raw = File.open(PATH, "rb") { |f| f.read }
        raw.force_encoding("UTF-8")
        raw.each_line do |line|
          line = line.strip
          next if line.empty? || line[0, 1] == "#"
          idx = line.index("=")
          next unless idx
          k = line[0, idx].strip
          v = line[(idx + 1)..-1].to_s.strip
          @data[k] = v if DEFAULTS.key?(k)
        end
      else
        save
      end
      @data
    rescue Exception => e
      Coop.log("Config load error: #{e.message}")
      @data = DEFAULTS.dup
    end

    def self.save
      d = @data || DEFAULTS.dup
      File.open(PATH, "wb") do |f|
        f.write("# Настройки CoopMod для Black Souls II\r\n")
        d.each { |k, v| f.write("#{k}=#{v}\r\n") }
      end
    rescue Exception => e
      Coop.log("Config save error: #{e.message}")
    end

    def self.get(k); data[k.to_s]; end
    def self.set(k, v); data[k.to_s] = v.to_s; save; end
    def self.bool?(k); data[k.to_s] == "1"; end
    def self.port; p = data["port"].to_i; p > 0 && p <= 65535 ? p : Coop::DEFAULT_PORT; end
    def self.nick; n = data["nick"].to_s.strip; n.empty? ? "Игрок" : n; end
    def self.host_ip; ip = data["host_ip"].to_s.strip; ip.empty? ? "127.0.0.1" : ip; end
  end

  #============================================================================
  # ■ Чистый JSON кодировщик/декодер для Ruby 1.9.2 без внешних библиотек
  #============================================================================
  module JSON
    def self.encode(obj)
      case obj
      when NilClass
        "null"
      when TrueClass
        "true"
      when FalseClass
        "false"
      when Integer
        obj.to_s
      when Float
        (obj.nan? || obj.infinite?) ? "0" : obj.to_s
      when Symbol
        encode_string(obj.to_s)
      when String
        encode_string(obj)
      when Array
        "[" + obj.collect { |e| encode(e) }.join(",") + "]"
      when Hash
        pairs = []
        obj.each do |k, v|
          pairs.push(encode_string(k.to_s) + ":" + encode(v))
        end
        "{" + pairs.join(",") + "}"
      else
        encode_string(obj.to_s)
      end
    end

    def self.encode_string(s)
      str = s.dup
      str.force_encoding("UTF-8")
      unless str.valid_encoding?
        str = str.encode("UTF-8", "CP1251", :invalid => :replace, :undef => :replace) rescue str.force_encoding("ASCII-8BIT")
      end
      out = '"'
      str.each_char do |ch|
        case ch
        when '"'  then out << '\"'
        when "\\" then out << "\\\\"
        when "\b" then out << '\b'
        when "\f" then out << '\f'
        when "\n" then out << '\n'
        when "\r" then out << '\r'
        when "\t" then out << '\t'
        else
          ord = ch.ord rescue 32
          if ord < 32
            out << sprintf("\\u%04x", ord)
          else
            out << ch
          end
        end
      end
      out << '"'
      out
    end

    def self.decode(str)
      s = str.dup
      s.force_encoding("UTF-8")
      parser = Parser.new(s)
      parser.parse
    end

    class Parser
      def initialize(str)
        @s = str
        @len = str.length
        @i = 0
      end

      def parse
        skip_ws
        return nil if @i >= @len
        parse_val
      end

      def skip_ws
        while @i < @len
          c = @s[@i, 1]
          break unless c == " " || c == "\t" || c == "\n" || c == "\r"
          @i += 1
        end
      end

      def parse_val
        skip_ws
        raise "Unexpected EOF" if @i >= @len
        c = @s[@i, 1]
        case c
        when "{" then parse_obj
        when "[" then parse_arr
        when '"' then parse_str
        when "t"
          raise "Invalid true" unless @s[@i, 4] == "true"
          @i += 4
          true
        when "f"
          raise "Invalid false" unless @s[@i, 5] == "false"
          @i += 5
          false
        when "n"
          raise "Invalid null" unless @s[@i, 4] == "null"
          @i += 4
          nil
        else
          parse_num
        end
      end

      def parse_obj
        @i += 1
        res = {}
        skip_ws
        if @s[@i, 1] == "}"
          @i += 1
          return res
        end
        loop do
          skip_ws
          raise "Expected string key" unless @s[@i, 1] == '"'
          k = parse_str
          skip_ws
          raise "Expected :" unless @s[@i, 1] == ":"
          @i += 1
          v = parse_val
          res[k] = v
          skip_ws
          ch = @s[@i, 1]
          if ch == "}"
            @i += 1
            return res
          elsif ch == ","
            @i += 1
          else
            raise "Expected , or } at #{@i}"
          end
        end
      end

      def parse_arr
        @i += 1
        res = []
        skip_ws
        if @s[@i, 1] == "]"
          @i += 1
          return res
        end
        loop do
          res.push(parse_val)
          skip_ws
          ch = @s[@i, 1]
          if ch == "]"
            @i += 1
            return res
          elsif ch == ","
            @i += 1
          else
            raise "Expected , or ] at #{@i}"
          end
        end
      end

      def parse_str
        @i += 1
        out = ""
        while @i < @len
          c = @s[@i, 1]
          if c == '"'
            @i += 1
            return out
          elsif c == "\\"
            @i += 1
            esc = @s[@i, 1]
            @i += 1
            case esc
            when '"'  then out << '"'
            when "\\" then out << "\\"
            when "/"  then out << "/"
            when "b"  then out << "\b"
            when "f"  then out << "\f"
            when "n"  then out << "\n"
            when "r"  then out << "\r"
            when "t"  then out << "\t"
            when "u"
              hex = @s[@i, 4]
              raise "Bad \\u escape" unless hex && hex.length == 4
              code = hex.to_i(16)
              @i += 4
              if code >= 0xD800 && code <= 0xDBFF && @s[@i, 2] == "\\u"
                hex2 = @s[@i + 2, 4]
                if hex2 && hex2.length == 4
                  lo = hex2.to_i(16)
                  if lo >= 0xDC00 && lo <= 0xDFFF
                    code = 0x10000 + ((code - 0xD800) << 10) + (lo - 0xDC00)
                    @i += 6
                  end
                end
              end
              out << [code].pack("U")
            else
              out << esc.to_s
            end
          else
            out << c
            @i += 1
          end
        end
        raise "Unterminated string"
      end

      def parse_num
        start = @i
        @i += 1 if @s[@i, 1] == "-"
        is_float = false
        while @i < @len
          c = @s[@i, 1]
          if c >= "0" && c <= "9"
            @i += 1
          elsif c == "." || c == "e" || c == "E" || c == "+" || c == "-"
            is_float = true if c == "." || c == "e" || c == "E"
            @i += 1
          else
            break
          end
        end
        num_str = @s[start, @i - start]
        raise "Invalid number at #{start}" if num_str.empty?
        is_float ? num_str.to_f : num_str.to_i
      end
    end
  end

  #============================================================================
  # ■ Расширенный ввод с клавиатуры (F5-F8 + ввод текста для IP/ника/чата)
  #============================================================================
  module KeyInput
    VK_BACK   = 0x08
    VK_RETURN = 0x0D
    VK_SHIFT  = 0x10
    VK_CONTROL= 0x11
    VK_ESCAPE = 0x1B
    VK_SPACE  = 0x20
    VK_V      = 0x56
    VK_F5     = 0x74
    VK_F6     = 0x75
    VK_F7     = 0x76
    VK_F8     = 0x77

    @prev = {}
    @curr = {}
    @text_mode = false

    def self.init_api
      return if @api_ready
      @api_ready = true
      @get_async = Win32API.new("user32", "GetAsyncKeyState", "I", "I")
      @get_fg    = Win32API.new("user32", "GetForegroundWindow", "V", "I")
      @get_wtpid = Win32API.new("user32", "GetWindowThreadProcessId", "IP", "I")
      @get_pid   = Win32API.new("kernel32", "GetCurrentProcessId", "V", "I")
      @get_kb    = Win32API.new("user32", "GetKeyboardState", "P", "I")
      @map_vk    = Win32API.new("user32", "MapVirtualKeyW", "II", "I")
      @to_uni    = Win32API.new("user32", "ToUnicode", "IIPPII", "I")
      @open_cb   = Win32API.new("user32", "OpenClipboard", "I", "I")
      @close_cb  = Win32API.new("user32", "CloseClipboard", "V", "I")
      @get_cb    = Win32API.new("user32", "GetClipboardData", "I", "I")
      @g_lock    = Win32API.new("kernel32", "GlobalLock", "I", "I")
      @g_unlock  = Win32API.new("kernel32", "GlobalUnlock", "I", "I")
      @lstrlen_w = Win32API.new("kernel32", "lstrlenW", "I", "I")
      @rtl_copy  = Win32API.new("kernel32", "RtlMoveMemory", "PII", "V")
      @my_pid    = @get_pid.call
      @pid_buf   = "\0" * 4
      @kb_buf    = "\0" * 256
      @uni_buf   = "\0" * 16
    rescue Exception => e
      Coop.log("KeyInput API error: #{e.message}")
      @api_failed = true
    end

    def self.focused?
      init_api
      return true if @api_failed
      hwnd = @get_fg.call
      return false if hwnd == 0
      @get_wtpid.call(hwnd, @pid_buf)
      @pid_buf.unpack("L")[0] == @my_pid
    end

    def self.text_mode=(v); @text_mode = v; end
    def self.text_mode?; @text_mode; end

    def self.update
      init_api
      return if @api_failed
      unless focused?
        @prev = {}
        @curr = {}
        return
      end
      @prev = @curr
      @curr = {}
      keys = [VK_F5, VK_F6, VK_F7, VK_F8]
      if @text_mode
        (0x08..0xDE).each { |vk| keys.push(vk) }
      end
      keys.uniq.each do |vk|
        @curr[vk] = (@get_async.call(vk) & 0x8000) != 0
      end
    end

    def self.press?(vk); !!@curr[vk]; end
    def self.trigger?(vk); !!@curr[vk] && !@prev[vk]; end

    def self.clipboard_text
      init_api
      return "" if @api_failed
      return "" if @open_cb.call(0) == 0
      text = ""
      begin
        h = @get_cb.call(13) # CF_UNICODETEXT
        if h != 0
          ptr = @g_lock.call(h)
          if ptr != 0
            begin
              wlen = @lstrlen_w.call(ptr)
              if wlen > 0 && wlen < 512
                buf = "\0" * (wlen * 2)
                @rtl_copy.call(buf, ptr, wlen * 2)
                buf.force_encoding("UTF-16LE")
                text = buf.encode("UTF-8", :invalid => :replace, :undef => :replace)
              end
            ensure
              @g_unlock.call(h)
            end
          end
        end
      ensure
        @close_cb.call
      end
      text
    rescue Exception
      ""
    end

    def self.typed_chars
      init_api
      return "" if @api_failed || !@text_mode || !focused?
      return "" if press?(VK_CONTROL)
      @get_kb.call(@kb_buf)
      # синхронизируем Shift из GetAsyncKeyState на случай рассинхрона GetKeyboardState
      if press?(VK_SHIFT)
        @kb_buf.setbyte(VK_SHIFT, 0x80)
      else
        @kb_buf.setbyte(VK_SHIFT, 0x00)
      end
      out = ""
      ((0x20..0x5A).to_a + (0x60..0x6F).to_a + (0xBA..0xDF).to_a).each do |vk|
        next unless trigger?(vk)
        scan = @map_vk.call(vk, 0)
        n = @to_uni.call(vk, scan, @kb_buf, @uni_buf, 8, 0)
        if n > 0
          w = @uni_buf[0, n * 2].dup
          w.force_encoding("UTF-16LE")
          ch = w.encode("UTF-8", :invalid => :replace, :undef => :replace)
          out << ch unless ch.empty? || ch.ord < 32
        end
      end
      out
    rescue Exception
      ""
    end
  end
end

# Блокируем стандартный Input на время текстового ввода (чтобы при вводе IP/чата герой не ходил и меню не закрывалось по Esc/X)
class << Input
  alias coop_orig_trigger? trigger?
  alias coop_orig_press?   press?
  alias coop_orig_repeat?  repeat?
  alias coop_orig_dir4     dir4
  alias coop_orig_dir8     dir8

  def trigger?(sym)
    return false if Coop::KeyInput.text_mode?
    coop_orig_trigger?(sym)
  end

  def press?(sym)
    return false if Coop::KeyInput.text_mode?
    coop_orig_press?(sym)
  end

  def repeat?(sym)
    return false if Coop::KeyInput.text_mode?
    coop_orig_repeat?(sym)
  end

  def dir4
    return 0 if Coop::KeyInput.text_mode?
    coop_orig_dir4
  end

  def dir8
    return 0 if Coop::KeyInput.text_mode?
    coop_orig_dir8
  end
end
