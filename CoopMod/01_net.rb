# encoding: utf-8
#==============================================================================
# ■ CoopMod/01_net.rb — Неблокирующий TCP поверх Winsock2 (ws2_32.dll)
#==============================================================================

module Coop
  module Net
    AF_INET      = 2
    SOCK_STREAM  = 1
    IPPROTO_TCP  = 6
    SOL_SOCKET   = 0xFFFF
    SO_REUSEADDR = 0x0004
    SO_KEEPALIVE = 0x0008
    TCP_NODELAY  = 0x0001
    FIONBIO      = -2147195266 # 0x8004667E как signed 32-bit int для Ruby 1.9.2
    WSAEWOULDBLOCK = 10035
    WSAEALREADY    = 10036
    WSAEISCONN     = 10056

    KEEPALIVE_TIMEOUT = 600.0 # 10 минут — не рвём связь при сворачивании/паузе
    STALL_WARN_SEC    = 10.0
    RECONNECT_WINDOW  = 600.0 # 10 минут авто-переподключения при выходе Хоста

    @wsa_ready    = false
    @role         = :none   # :none, :host, :client
    @state        = :idle   # :idle, :listening, :connecting, :connected, :reconnecting, :reconnecting_wait
    @listen_sock  = -1
    @sock         = -1

    # Закрываем сокеты от предыдущей сессии при F12 (RGSSReset)
    if defined?($coop_active_sockets) && $coop_active_sockets.is_a?(Array)
      fn_c = Win32API.new("ws2_32", "closesocket", "I", "I") rescue nil
      if fn_c
        $coop_active_sockets.each { |sid| fn_c.call(sid) rescue nil if sid && sid >= 0 }
      end
    end
    $coop_active_sockets = []
    @send_buf     = "".force_encoding("ASCII-8BIT")
    @recv_buf     = "".force_encoding("ASCII-8BIT")
    @recv_tmp     = ("\0" * 16384).force_encoding("ASCII-8BIT")
    @handlers     = {}
    @last_recv_at = Time.now
    @last_ping_at = Time.now
    @last_update_at = Time.now
    @conn_start   = Time.now
    @last_error   = ""
    @peer_ip      = ""
    @reconnect_ip = ""
    @reconnect_port = 24816
    @reconnect_at = Time.now
    @reconnect_until = Time.now
    @manual_disconnect = false

    def self.role; @role; end
    def self.state; @state; end
    def self.last_error; @last_error; end
    def self.peer_ip; @peer_ip; end
    def self.host?; @role == :host; end
    def self.client?; @role == :client; end
    def self.active?; @role != :none && @state != :idle; end
    def self.connected?; @state == :connected && @sock >= 0; end
    def self.reconnecting?; @role == :client && (@state == :reconnecting || @state == :reconnecting_wait); end
    def self.peer_silent_seconds
      return 0.0 unless connected?
      Time.now - @last_recv_at
    end

    def self.init_winsock
      return true if @wsa_ready
      @fn_startup  = Win32API.new("ws2_32", "WSAStartup", "IP", "I")
      @fn_cleanup  = Win32API.new("ws2_32", "WSACleanup", "V", "I")
      @fn_err      = Win32API.new("ws2_32", "WSAGetLastError", "V", "I")
      @fn_socket   = Win32API.new("ws2_32", "socket", "III", "I")
      @fn_close    = Win32API.new("ws2_32", "closesocket", "I", "I")
      @fn_ioctl    = Win32API.new("ws2_32", "ioctlsocket", "IIP", "I")
      @fn_setsock  = Win32API.new("ws2_32", "setsockopt", "IIIPI", "I")
      @fn_bind     = Win32API.new("ws2_32", "bind", "IPI", "I")
      @fn_listen   = Win32API.new("ws2_32", "listen", "II", "I")
      @fn_accept   = Win32API.new("ws2_32", "accept", "IPP", "I")
      @fn_connect  = Win32API.new("ws2_32", "connect", "IPI", "I")
      @fn_select   = Win32API.new("ws2_32", "select", "IIPPP", "I")
      @fn_send     = Win32API.new("ws2_32", "send", "IPII", "I")
      @fn_recv     = Win32API.new("ws2_32", "recv", "IPII", "I")

      wsadata = ("\0" * 408).force_encoding("ASCII-8BIT")
      rc = @fn_startup.call(0x0202, wsadata)
      if rc != 0
        @last_error = "WSAStartup error #{rc}"
        Coop.log(@last_error)
        return false
      end
      @wsa_ready = true
      Coop.log("Winsock2 initialized OK")
      true
    rescue Exception => e
      @last_error = "Winsock2 init exception: #{e.message}"
      Coop.log(@last_error)
      false
    end

    def self.pack_sockaddr(ip_str, port)
      parts = ip_str.to_s.strip.split(".")
      return nil unless parts.size == 4
      octs = parts.collect { |p| p.to_i }
      return nil if octs.any? { |n| n < 0 || n > 255 }
      # проверям что каждая часть - число
      parts.each { |p| return nil unless p =~ /^\d+$/ }
      buf = [AF_INET, port.to_i, octs[0], octs[1], octs[2], octs[3]].pack("vnCCCC")
      buf + ("\0" * 8).force_encoding("ASCII-8BIT")
    end

    def self.set_nonblocking(s)
      arg = [1].pack("L").force_encoding("ASCII-8BIT")
      @fn_ioctl.call(s, FIONBIO, arg)
    end

    def self.configure_socket(s)
      one = [1].pack("L").force_encoding("ASCII-8BIT")
      @fn_setsock.call(s, SOL_SOCKET, SO_REUSEADDR, one, 4)
      @fn_setsock.call(s, SOL_SOCKET, SO_KEEPALIVE, one, 4)
      @fn_setsock.call(s, IPPROTO_TCP, TCP_NODELAY, one, 4)
      set_nonblocking(s)
    end

    def self.shutdown_sockets
      if @sock >= 0
        @fn_close.call(@sock) rescue nil
        $coop_active_sockets.delete(@sock) if $coop_active_sockets
        @sock = -1
      end
      if @listen_sock >= 0
        @fn_close.call(@listen_sock) rescue nil
        $coop_active_sockets.delete(@listen_sock) if $coop_active_sockets
        @listen_sock = -1
      end
      @send_buf = "".force_encoding("ASCII-8BIT")
      @recv_buf = "".force_encoding("ASCII-8BIT")
    end

    def self.local_ipv4s
      return [] unless init_winsock
      fn_ghn  = Win32API.new("ws2_32", "gethostname", "PI", "I")
      fn_ghbn = Win32API.new("ws2_32", "gethostbyname", "P", "I")
      fn_rmem = Win32API.new("kernel32", "RtlMoveMemory", "PII", "V")
      name = ("\0" * 256).force_encoding("ASCII-8BIT")
      return [] if fn_ghn.call(name, 256) != 0
      name = name.split("\0")[0] || ""
      he_ptr = fn_ghbn.call(name)
      return [] if he_ptr == 0
      # struct hostent (x86): h_name(4), h_aliases(4), h_addrtype(2), h_length(2), h_addr_list(4)
      he = ("\0" * 16).force_encoding("ASCII-8BIT")
      fn_rmem.call(he, he_ptr, 16)
      _, _, addrtype, addrlen, list_ptr = he.unpack("LLSS L".delete(" "))
      return [] unless addrtype == AF_INET && addrlen == 4 && list_ptr != 0
      ips = []
      16.times do |i|
        pbuf = ("\0" * 4).force_encoding("ASCII-8BIT")
        fn_rmem.call(pbuf, list_ptr + i * 4, 4)
        addr_ptr = pbuf.unpack("L")[0]
        break if addr_ptr == 0
        ipbuf = ("\0" * 4).force_encoding("ASCII-8BIT")
        fn_rmem.call(ipbuf, addr_ptr, 4)
        ip = ipbuf.unpack("CCCC").join(".")
        ips.push(ip) unless ip == "127.0.0.1"
      end
      ips.uniq
    rescue Exception
      []
    end

    def self.disconnect(reason = "", manual = true)
      was_connected = connected?
      shutdown_sockets
      @manual_disconnect = manual
      @reconnect_ip = "" if manual
      @role = :none
      @state = :idle
      @peer_ip = ""
      @last_error = reason unless reason.empty?
      Coop.log("Disconnected (#{reason})")
      if was_connected && Coop.respond_to?(:on_peer_disconnected)
        Coop.on_peer_disconnected(reason)
      end
    end

    def self.start_host(port = Coop::Config.port)
      shutdown_sockets
      @manual_disconnect = false
      @reconnect_ip = ""
      return false unless init_winsock
      s = @fn_socket.call(AF_INET, SOCK_STREAM, IPPROTO_TCP)
      if s < 0
        @last_error = "socket() failed: #{@fn_err.call}"
        Coop.log(@last_error)
        return false
      end
      configure_socket(s)
      addr = pack_sockaddr("0.0.0.0", port)
      if @fn_bind.call(s, addr, 16) != 0
        err = @fn_err.call
        @fn_close.call(s)
        @last_error = "bind(#{port}) failed: WSA #{err}"
        Coop.log(@last_error)
        return false
      end
      if @fn_listen.call(s, 2) != 0
        err = @fn_err.call
        @fn_close.call(s)
        @last_error = "listen() failed: WSA #{err}"
        Coop.log(@last_error)
        return false
      end
      @listen_sock = s
      $coop_active_sockets.push(s) if $coop_active_sockets
      @role = :host
      @state = :listening
      @last_error = ""
      Coop.log("Hosting TCP on 0.0.0.0:#{port}")
      true
    end

    def self.connect_to(ip, port = Coop::Config.port)
      shutdown_sockets
      @manual_disconnect = false
      return false unless init_winsock
      addr = pack_sockaddr(ip, port)
      unless addr
        @last_error = "Неверный IP-адрес: #{ip}"
        return false
      end
      s = @fn_socket.call(AF_INET, SOCK_STREAM, IPPROTO_TCP)
      if s < 0
        @last_error = "socket() failed: #{@fn_err.call}"
        return false
      end
      configure_socket(s)
      rc = @fn_connect.call(s, addr, 16)
      @sock = s
      $coop_active_sockets.push(s) if $coop_active_sockets
      @role = :client
      @peer_ip = ip
      @reconnect_ip = ip
      @reconnect_port = port.to_i
      @conn_start = Time.now
      @last_error = ""
      if rc == 0
        on_tcp_connected
      else
        err = @fn_err.call
        if err == WSAEWOULDBLOCK || err == WSAEALREADY
          @state = :connecting
          Coop.log("Connecting to #{ip}:#{port}...")
        else
          @fn_close.call(@sock)
          $coop_active_sockets.delete(@sock) if $coop_active_sockets
          @sock = -1
          @role = :none
          @state = :idle
          @last_error = "Ошибка подключения: WSA #{err}"
          Coop.log(@last_error)
          return false
        end
      end
      true
    end

    def self.start_reconnect_attempt
      return unless @role == :client && !@reconnect_ip.empty? && init_winsock
      addr = pack_sockaddr(@reconnect_ip, @reconnect_port)
      return unless addr
      s = @fn_socket.call(AF_INET, SOCK_STREAM, IPPROTO_TCP)
      if s < 0
        @state = :reconnecting
        @reconnect_at = Time.now + 2.5
        return
      end
      configure_socket(s)
      rc = @fn_connect.call(s, addr, 16)
      @sock = s
      $coop_active_sockets.push(s) if $coop_active_sockets
      @peer_ip = @reconnect_ip
      @conn_start = Time.now
      if rc == 0
        on_tcp_connected
      else
        err = @fn_err.call
        if err == WSAEWOULDBLOCK || err == WSAEALREADY
          @state = :reconnecting_wait
        else
          @fn_close.call(@sock) rescue nil
          $coop_active_sockets.delete(@sock) if $coop_active_sockets
          @sock = -1
          @state = :reconnecting
          @reconnect_at = Time.now + 2.5
        end
      end
    end

    def self.on_tcp_connected
      @state = :connected
      @last_recv_at = Time.now
      @last_ping_at = Time.now
      @last_update_at = Time.now
      @last_error = ""
      Coop.log("TCP connected (#{@role}, peer=#{@peer_ip})")
      Coop.on_tcp_connected if Coop.respond_to?(:on_tcp_connected)
    end

    def self.on(msg_type, &block)
      @handlers[msg_type.to_s] = block
    end

    def self.send_msg(msg_type, payload = {})
      return false unless connected?
      pkt = payload.merge("t" => msg_type.to_s)
      line = (Coop::JSON.encode(pkt) + "\n").force_encoding("ASCII-8BIT")
      @send_buf << line
      flush_send
      true
    rescue Exception => e
      Coop.log("send_msg(#{msg_type}) error: #{e.message}")
      false
    end

    def self.flush_send
      return if @send_buf.empty? || @sock < 0
      loop do
        break if @send_buf.empty?
        chunk = @send_buf.bytesize > 16384 ? @send_buf[0, 16384] : @send_buf
        sent = @fn_send.call(@sock, chunk, chunk.bytesize, 0)
        if sent > 0
          @send_buf = @send_buf[sent..-1] || "".force_encoding("ASCII-8BIT")
        elsif sent == 0
          break
        else
          err = @fn_err.call
          if err == WSAEWOULDBLOCK
            break
          else
            handle_drop("Ошибка отправки: WSA #{err}")
            break
          end
        end
      end
    end

    def self.handle_drop(reason)
      was_role = @role
      if @sock >= 0
        @fn_close.call(@sock) rescue nil
        $coop_active_sockets.delete(@sock) if $coop_active_sockets
        @sock = -1
      end
      @send_buf = "".force_encoding("ASCII-8BIT")
      @recv_buf = "".force_encoding("ASCII-8BIT")
      if was_role == :host && @listen_sock >= 0
        # Хост остаётся в режиме ожидания переподключения друга!
        @state = :listening
        @peer_ip = ""
        @last_error = reason
        Coop.log("Peer dropped (#{reason}), host still listening")
        Coop.on_peer_disconnected(reason) if Coop.respond_to?(:on_peer_disconnected)
      elsif was_role == :client && !@manual_disconnect && !@reconnect_ip.empty? &&
            defined?(Coop::State) && Coop::State.in_world?
        # Клиент в мире пробует переподключиться в фоне, не выкидывая из игры
        @state = :reconnecting
        @reconnect_at = Time.now + 2.0
        @reconnect_until = Time.now + RECONNECT_WINDOW
        @last_error = reason
        Coop.log("Client link dropped (#{reason}), will auto-reconnect to #{@reconnect_ip}:#{@reconnect_port}")
        Coop.on_peer_disconnected("#{reason} (переподключение...)") if Coop.respond_to?(:on_peer_disconnected)
      else
        disconnect(reason, true)
      end
    end

    def self.poll_accept
      return if @listen_sock < 0 || @state != :listening
      addr_buf = ("\0" * 16).force_encoding("ASCII-8BIT")
      len_buf  = [16].pack("L").force_encoding("ASCII-8BIT")
      cli = @fn_accept.call(@listen_sock, addr_buf, len_buf)
      if cli >= 0
        configure_socket(cli)
        @sock = cli
        $coop_active_sockets.push(cli) if $coop_active_sockets
        octs = addr_buf[4, 4].unpack("CCCC")
        @peer_ip = octs.join(".")
        on_tcp_connected
      end
    end

    def self.poll_connecting(silent_retry = false)
      return if @sock < 0 || (@state != :connecting && @state != :reconnecting_wait)
      wfds = ([1, @sock].pack("LL") + "\0" * 252).force_encoding("ASCII-8BIT")
      efds = ([1, @sock].pack("LL") + "\0" * 252).force_encoding("ASCII-8BIT")
      tv   = [0, 0].pack("LL").force_encoding("ASCII-8BIT")
      rc   = @fn_select.call(0, 0, wfds, efds, tv)
      if rc > 0
        wcount = wfds[0, 4].unpack("L")[0]
        ecount = efds[0, 4].unpack("L")[0]
        if ecount > 0
          if silent_retry
            @fn_close.call(@sock) rescue nil
            $coop_active_sockets.delete(@sock) if $coop_active_sockets
            @sock = -1
            @state = :reconnecting
            @reconnect_at = Time.now + 2.5
          else
            disconnect("Не удалось подключиться к серверу", true)
          end
          return
        elsif wcount > 0
          on_tcp_connected
          return
        end
      end
      limit = silent_retry ? 5.0 : 10.0
      if Time.now - @conn_start > limit
        if silent_retry
          @fn_close.call(@sock) rescue nil
          $coop_active_sockets.delete(@sock) if $coop_active_sockets
          @sock = -1
          @state = :reconnecting
          @reconnect_at = Time.now + 2.5
        else
          disconnect("Таймаут подключения (10 сек)", true)
        end
      end
    end

    def self.poll_recv
      return unless connected?
      256.times do
        n = @fn_recv.call(@sock, @recv_tmp, @recv_tmp.bytesize, 0)
        if n > 0
          @last_recv_at = Time.now
          @recv_buf << @recv_tmp[0, n]
        elsif n == 0
          handle_drop("Напарник отключился")
          return
        else
          err = @fn_err.call
          if err == WSAEWOULDBLOCK
            break
          else
            handle_drop("Соединение разорвано: WSA #{err}")
            return
          end
        end
      end

      while (nl = @recv_buf.index("\n"))
        line = @recv_buf[0, nl]
        @recv_buf = @recv_buf[(nl + 1)..-1] || "".force_encoding("ASCII-8BIT")
        line.force_encoding("UTF-8")
        next if line.strip.empty?
        begin
          msg = Coop::JSON.decode(line)
          next unless msg.is_a?(Hash)
          t = msg["t"].to_s
          if t == "PING"
            send_msg("PONG")
          elsif t == "PONG"
            # ok
          elsif @handlers[t]
            @handlers[t].call(msg)
          end
        rescue Exception => e
          Coop.log("Packet parse/dispatch error: #{e.message} | line=#{line[0, 200]}")
        end
      end
    end

    def self.update
      return unless active?
      now = Time.now
      if @last_update_at && (now - @last_update_at > 3.0)
        # Если окно было свёрнуто / на паузе — даём время вычитать входящие пакеты
        @last_recv_at = now if connected? && (now - @last_recv_at > STALL_WARN_SEC)
        @last_ping_at = now - 2.0
      end
      @last_update_at = now

      poll_accept if @role == :host && @state == :listening
      if @role == :client
        if @state == :reconnecting
          if now >= @reconnect_until
            disconnect("Таймаут переподключения", true)
            Coop::HUD.toast("Не удалось переподключиться к Хосту") if defined?(Coop::HUD)
          elsif now >= @reconnect_at
            start_reconnect_attempt
          end
          return
        elsif @state == :connecting || @state == :reconnecting_wait
          poll_connecting(@state == :reconnecting_wait)
          return
        end
      end

      if connected?
        flush_send
        poll_recv
        if connected?
          now = Time.now
          ping_gap = (now - @last_recv_at >= 6.0) ? 10.0 : 2.0
          if now - @last_ping_at >= ping_gap
            @last_ping_at = now
            send_msg("PING")
          end
          if now - @last_recv_at >= KEEPALIVE_TIMEOUT
            handle_drop("Таймаут связи с напарником")
          end
        end
      end
    end
  end
end
