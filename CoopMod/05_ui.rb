# encoding: utf-8
#==============================================================================
# ■ CoopMod/05_ui.rb — Титульное лобби, Co-op HUD, стрелка дистанции и чат
#==============================================================================

module Coop
  module HUD
    @viewport = nil
    @panel = nil
    @arrow = nil
    @banner = nil
    @toast_sprite = nil
    @chat_sprite = nil
    @toasts = []
    @chat_open = false
    @chat_text = ""
    @last_panel_key = nil
    @last_arrow_key = nil
    @last_banner_key = nil
    @last_chat_key = nil

    def self.chat_open?; @chat_open; end

    def self.ensure_sprites
      if @viewport.nil? || @viewport.disposed?
        @viewport = Viewport.new(0, 0, Graphics.width, Graphics.height)
        @viewport.z = 9999
      end
      if @panel.nil? || @panel.disposed?
        @panel = Sprite.new(@viewport)
        @panel.bitmap = Bitmap.new(224, 82)
        @panel.x = Graphics.width - 230
        @panel.y = 6
      end
      if @arrow.nil? || @arrow.disposed?
        @arrow = Sprite.new(@viewport)
        @arrow.bitmap = Bitmap.new(160, 36)
        @arrow.ox = 80
        @arrow.oy = 18
      end
      if @banner.nil? || @banner.disposed?
        @banner = Sprite.new(@viewport)
        @banner.bitmap = Bitmap.new(320, 30)
        @banner.x = (Graphics.width - 320) / 2
        @banner.y = 8
      end
      if @toast_sprite.nil? || @toast_sprite.disposed?
        @toast_sprite = Sprite.new(@viewport)
        @toast_sprite.bitmap = Bitmap.new(380, 120)
        @toast_sprite.x = 8
        @toast_sprite.y = 8
      end
      if @chat_sprite.nil? || @chat_sprite.disposed?
        @chat_sprite = Sprite.new(@viewport)
        @chat_sprite.bitmap = Bitmap.new(520, 36)
        @chat_sprite.x = (Graphics.width - 520) / 2
        @chat_sprite.y = Graphics.height - 46
      end
    end

    def self.toast(text)
      Coop.log("[TOAST] #{text}")
      @toasts.push({ "text" => text.to_s, "until" => Time.now + 4.5 })
      @toasts.shift while @toasts.size > 4
      @toasts_dirty = true
    end

    def self.open_chat
      return unless Coop::Net.connected?
      @chat_open = true
      @chat_text = ""
      Coop::KeyInput.text_mode = true
      @last_chat_key = nil
    end

    def self.close_chat
      @chat_open = false
      @chat_text = ""
      Coop::KeyInput.text_mode = false
      @last_chat_key = nil
    end

    def self.update
      ensure_sprites
      update_chat_input
      update_toasts
      update_panel
      update_arrow
      update_banner
    rescue Exception => e
      Coop.log("HUD update error: #{e.message}")
    end

    def self.update_chat_input
      if @chat_open
        if Coop::KeyInput.trigger?(Coop::KeyInput::VK_ESCAPE)
          close_chat
          return
        elsif Coop::KeyInput.trigger?(Coop::KeyInput::VK_RETURN)
          msg = @chat_text.strip
          unless msg.empty?
            Coop::Net.send_msg("CHAT", { "nick" => Coop::Config.nick, "msg" => msg })
            toast("#{Coop::Config.nick}: #{msg}")
          end
          close_chat
          return
        elsif Coop::KeyInput.trigger?(Coop::KeyInput::VK_BACK)
          @chat_text = @chat_text[0, @chat_text.length - 1] unless @chat_text.empty?
        elsif Coop::KeyInput.press?(Coop::KeyInput::VK_CONTROL) && Coop::KeyInput.trigger?(Coop::KeyInput::VK_V)
          clip = Coop::KeyInput.clipboard_text.gsub(/[\r\n]/, " ")
          @chat_text << clip[0, 80] unless clip.empty?
        else
          ch = Coop::KeyInput.typed_chars
          @chat_text << ch if ch && !ch.empty? && @chat_text.length < 70
        end
        @chat_sprite.visible = true
        key = @chat_text
        if key != @last_chat_key
          @last_chat_key = key
          bmp = @chat_sprite.bitmap
          bmp.clear
          bmp.fill_rect(0, 0, 520, 36, Color.new(12, 12, 18, 225))
          bmp.fill_rect(0, 0, 520, 2, Color.new(120, 170, 230, 220))
          bmp.fill_rect(0, 34, 520, 2, Color.new(120, 170, 230, 220))
          bmp.font.size = 16
          bmp.font.color = Color.new(235, 245, 255)
          bmp.draw_text(10, 4, 500, 28, "Чат: #{@chat_text}_")
        end
      else
        @chat_sprite.visible = false
        if (SceneManager.scene_is?(Scene_Map) || SceneManager.scene_is?(Scene_Battle)) &&
           !Coop::KeyInput.text_mode?
          if Coop::KeyInput.trigger?(Coop::KeyInput::VK_F5)
            Coop::Battle.handle_f5_hotkey if defined?(Coop::Battle)
          elsif Coop::KeyInput.trigger?(Coop::KeyInput::VK_F6) && SceneManager.scene_is?(Scene_Map)
            Coop::MapSync.teleport_to_partner if defined?(Coop::MapSync)
          elsif Coop::KeyInput.trigger?(Coop::KeyInput::VK_F7) && Coop::Net.connected?
            open_chat
          elsif Coop::KeyInput.trigger?(Coop::KeyInput::VK_F8) && SceneManager.scene_is?(Scene_Map) && !$game_message.busy?
            SceneManager.call(Scene_CoopMenu)
          end
        end
      end
    end

    def self.update_toasts
      now = Time.now
      before = @toasts.size
      @toasts.reject! { |t| now >= t["until"] }
      @toasts_dirty = true if @toasts.size != before
      unless Coop::Config.bool?("show_toasts")
        @toast_sprite.visible = false
        return
      end
      if @toasts.empty?
        @toast_sprite.visible = false
        return
      end
      @toast_sprite.visible = true
      return unless @toasts_dirty
      @toasts_dirty = false
      bmp = @toast_sprite.bitmap
      bmp.clear
      bmp.font.size = 15
      @toasts.each_with_index do |t, idx|
        y = idx * 24
        bmp.fill_rect(0, y, 376, 22, Color.new(10, 10, 16, 190))
        bmp.font.color = Color.new(240, 235, 210)
        bmp.draw_text(6, y, 364, 22, t["text"])
      end
    end

    def self.update_panel
      in_play = Coop::Net.active? && Coop::State.in_world? &&
                (SceneManager.scene_is?(Scene_Map) || SceneManager.scene_is?(Scene_Battle)) &&
                Coop::Config.bool?("show_hud")
      unless in_play
        @panel.visible = false
        return
      end
      @panel.visible = true
      rp = Coop::State.remote_pos
      silent_sec = Coop::Net.connected? ? Coop::Net.peer_silent_seconds.to_i : 0
      if Coop::Net.connected?
        same_map = ($game_map && rp["map_id"].to_i == $game_map.map_id && rp["map_id"].to_i > 0)
        dist = 0
        if same_map && $game_player
          dist = ($game_player.x - rp["x"].to_i).abs + ($game_player.y - rp["y"].to_i).abs
        end
        loc_str = if silent_sec >= 10
          "На паузе / свёрнут (#{silent_sec}с)"
        elsif rp["in_battle"]
          "[В БОЮ] #{rp['map_name']}"
        elsif same_map
          dist > 12 ? "Далеко (#{dist} тайл.)" : "Рядом (#{dist} тайл.)"
        else
          "Ушёл: #{rp['map_name']}"
        end
        key = [true, rp["name"], rp["hp"], rp["mhp"], rp["lv"], loc_str, Coop::Battle.invite_pending != nil, silent_sec >= 10]
      else
        key = [false, Coop::Net.role, Coop::Net.state]
      end

      return if key == @last_panel_key
      @last_panel_key = key

      bmp = @panel.bitmap
      bmp.clear
      bmp.fill_rect(0, 0, 224, 82, Color.new(10, 12, 18, 195))
      bmp.fill_rect(0, 0, 224, 1, Color.new(90, 130, 175, 220))
      bmp.fill_rect(0, 81, 224, 1, Color.new(90, 130, 175, 220))
      bmp.font.size = 14

      if Coop::Net.connected?
        bmp.font.color = Color.new(130, 225, 255)
        bmp.draw_text(6, 2, 212, 18, "● #{rp['name']} (Ур.#{rp['lv']})")
        # Полоска HP напарника
        hp = rp["hp"].to_i
        mhp = [rp["mhp"].to_i, 1].max
        ratio = [[hp.to_f / mhp, 0.0].max, 1.0].min
        bmp.fill_rect(6, 22, 120, 10, Color.new(40, 15, 15, 230))
        bmp.fill_rect(6, 22, (120 * ratio).to_i, 10, Color.new(205, 55, 65, 240))
        bmp.font.color = Color.new(240, 240, 240)
        bmp.draw_text(132, 18, 88, 18, "#{hp}/#{mhp}")
        bmp.font.color = silent_sec >= 10 ? Color.new(240, 200, 110) : (rp["in_battle"] ? Color.new(255, 130, 120) : Color.new(220, 220, 180))
        bmp.draw_text(6, 37, 212, 20, key[5])
        bmp.font.size = 12
        bmp.font.color = Color.new(165, 175, 195)
        bmp.draw_text(6, 60, 212, 18, "F5 Бой | F6 К другу | F7 Чат | F8 Меню")
      elsif Coop::Net.reconnecting?
        bmp.font.color = Color.new(245, 190, 95)
        bmp.draw_text(6, 12, 212, 22, "○ Переподключение к Хосту...")
        bmp.font.size = 12
        bmp.font.color = Color.new(175, 180, 195)
        bmp.draw_text(6, 38, 212, 18, "#{Coop::Config.host_ip}:#{Coop::Config.port}")
        bmp.draw_text(6, 58, 212, 18, "F8 — меню коопа")
      else
        bmp.font.color = Color.new(235, 195, 110)
        txt = Coop::Net.host? ? "○ Хост: ожидание друга..." : "○ Нет соединения"
        bmp.draw_text(6, 12, 212, 22, txt)
        bmp.font.size = 12
        bmp.font.color = Color.new(170, 175, 190)
        bmp.draw_text(6, 40, 212, 18, "Порт: #{Coop::Config.port}")
        bmp.draw_text(6, 58, 212, 18, "F8 — меню коопа")
      end
    end

    def self.update_arrow
      show = Coop::Net.connected? && Coop::State.in_world? && SceneManager.scene_is?(Scene_Map) &&
             Coop::Config.bool?("show_hud") && $coop_remote_player &&
             $coop_remote_player.visible_on_current_map?
      unless show
        @arrow.visible = false
        return
      end
      sx = $coop_remote_player.screen_x
      sy = $coop_remote_player.screen_y - 16
      if sx >= 16 && sx <= Graphics.width - 16 && sy >= 16 && sy <= Graphics.height - 16
        @arrow.visible = false
        return
      end
      @arrow.visible = true
      cx = Graphics.width / 2.0
      cy = Graphics.height / 2.0
      dx = sx - cx
      dy = sy - cy
      ang = Math.atan2(dy, dx)
      # Клампим к краям экрана
      max_x = cx - 86
      max_y = cy - 26
      scale = [dx.abs / max_x, dy.abs / max_y, 1.0].max
      ax = (cx + dx / scale).to_i
      ay = (cy + dy / scale).to_i
      @arrow.x = ax
      @arrow.y = ay

      deg = ang * 180.0 / Math::PI
      glyph = if deg >= -22.5 && deg < 22.5 then "→"
      elsif deg >= 22.5 && deg < 67.5 then "↘"
      elsif deg >= 67.5 && deg < 112.5 then "↓"
      elsif deg >= 112.5 && deg < 157.5 then "↙"
      elsif deg >= -67.5 && deg < -22.5 then "↗"
      elsif deg >= -112.5 && deg < -67.5 then "↑"
      elsif deg >= -157.5 && deg < -112.5 then "↖"
      else "←"
      end

      rp = Coop::State.remote_pos
      tiles = ($game_player.x - rp["x"].to_i).abs + ($game_player.y - rp["y"].to_i).abs
      label = "#{glyph} #{rp['name']} (#{tiles}т)"
      if label != @last_arrow_key
        @last_arrow_key = label
        bmp = @arrow.bitmap
        bmp.clear
        bmp.fill_rect(8, 6, 144, 24, Color.new(12, 16, 26, 210))
        bmp.font.size = 14
        bmp.font.bold = true
        bmp.font.color = Color.new(130, 225, 255)
        bmp.draw_text(8, 6, 144, 24, label, 1)
      end
    end

    def self.update_banner
      txt = nil
      if SceneManager.scene_is?(Scene_Battle) && Coop::Battle.active?
        rp = Coop::State.remote_pos
        if Coop::Battle.waiting_remote_turn?
          txt = "Ожидание хода: #{rp['name']}..."
        elsif Coop::Battle.client_coop? && !Coop::Battle.client_my_turn?
          txt = "Бой с #{rp['name']} — ожидание хода..."
        end
      elsif @h_act && Time.now < @h_act["until"]
        txt = "#{@h_act['nick']}: #{@h_act['verb']}!"
      elsif @h_act
        @h_act = nil
      end
      unless txt
        @banner.visible = false
        return
      end
      @banner.visible = true
      if txt != @last_banner_key
        @last_banner_key = txt
        bmp = @banner.bitmap
        bmp.clear
        is_h = (!SceneManager.scene_is?(Scene_Battle) && @h_act != nil)
        bmp.fill_rect(0, 0, 320, 30, Color.new(is_h ? 28 : 16, 12, 22, 215))
        bmp.fill_rect(0, 28, 320, 2, is_h ? Color.new(235, 110, 175, 235) : Color.new(220, 175, 95, 230))
        bmp.font.size = 16
        bmp.font.color = is_h ? Color.new(255, 175, 220) : Color.new(255, 225, 145)
        bmp.draw_text(0, 2, 320, 26, txt, 1)
      end
    end

    def self.clear_h_act
      @h_act = nil
    end

    def self.register_handlers
      Coop::Net.on("CHAT") do |msg|
        toast("#{msg['nick']}: #{msg['msg']}")
      end
      Coop::Net.on("H_ACT") do |msg|
        @h_act = { "nick" => msg["nick"].to_s, "verb" => msg["verb"].to_s, "until" => Time.now + 300.0 }
      end
      Coop::Net.on("H_END") do |_msg|
        @h_act = nil
      end
    end
  end
end

Coop::HUD.register_handlers

#==============================================================================
# ■ Глобальный тик в Graphics.update (все сцены, бои, ожидания)
#==============================================================================
class << Graphics
  alias coop_gfx_update update
  def update
    coop_gfx_update
    return if @coop_in_tick
    @coop_in_tick = true
    begin
      Coop::KeyInput.update
      Coop::Net.update
      Coop::HUD.update
      Coop::Dialogues.update if defined?(Coop::Dialogues)
    ensure
      @coop_in_tick = false
    end
  end
end

#==============================================================================
# ■ Титульное меню: Хост / Подключиться
#==============================================================================
class Window_TitleCommand < Window_Command
  def window_width
    return 240
  end

  def update_placement
    self.x = (Graphics.width - width) / 2
    self.y = (Graphics.height * 1.45 - height) / 2
  end

  alias coop_title_make_cmd make_command_list
  def make_command_list
    coop_title_make_cmd
    add_command("Кооп: Создать (Хост)", :coop_host)
    add_command("Кооп: Подключиться", :coop_join)
  end
end

class Scene_Title < Scene_Base
  alias coop_title_start start
  def start
    Coop::State.in_world = false
    Coop::State.reset_session
    Coop::Battle.reset_battle_state
    Coop::Net.disconnect("") if Coop::Net.active?
    coop_title_start
  end

  alias coop_title_create_cmd create_command_window
  def create_command_window
    coop_title_create_cmd
    @command_window.set_handler(:coop_host, method(:command_coop_host))
    @command_window.set_handler(:coop_join, method(:command_coop_join))
  end

  def command_coop_host
    close_command_window
    SceneManager.call(Scene_CoopHost)
  end

  def command_coop_join
    close_command_window
    SceneManager.call(Scene_CoopJoin)
  end
end

#==============================================================================
# ■ Сцена создания хоста (показывает IP для Radmin VPN + выбор Новая игра / Сейв)
#==============================================================================
class Window_CoopHostCmd < Window_Command
  def initialize
    super((Graphics.width - 340) / 2, 210)
  end
  def window_width; 340; end
  def make_command_list
    add_command("Начать новую игру (Хост)", :new_game)
    add_command("Загрузить сохранение (Хост)", :continue, DataManager.save_file_exists?)
    add_command("Никнейм: #{Coop::Config.nick}", :edit_nick)
    add_command("Порт: #{Coop::Config.port}", :edit_port)
    add_command("Назад", :cancel)
  end
end

class Scene_CoopHost < Scene_MenuBase
  def start
    super
    Coop::Net.start_host(Coop::Config.port) unless Coop::Net.host?
    @info_win = Window_Base.new((Graphics.width - 520) / 2, 24, 520, 176)
    refresh_info
    @cmd = Window_CoopHostCmd.new
    @cmd.set_handler(:new_game, method(:on_new_game))
    @cmd.set_handler(:continue, method(:on_continue))
    @cmd.set_handler(:edit_nick, method(:on_edit_nick))
    @cmd.set_handler(:edit_port, method(:on_edit_port))
    @cmd.set_handler(:cancel, method(:on_cancel))
    @editing = nil
    @edit_buf = ""
  end

  def refresh_info
    bmp = @info_win.contents
    bmp.clear
    ips = Coop::Net.local_ipv4s
    ip_txt = ips.empty? ? "127.0.0.1" : ips.join("  /  ")
    @info_win.change_color(@info_win.system_color)
    bmp.draw_text(0, 0, 496, 24, "Создание кооп-сессии (Хост)")
    @info_win.change_color(@info_win.normal_color)
    bmp.draw_text(0, 30, 496, 24, "Ваши IP (для друга в Radmin VPN): #{ip_txt}")
    bmp.draw_text(0, 56, 496, 24, "Порт: #{Coop::Config.port}")
    if Coop::Net.connected?
      @info_win.change_color(@info_win.text_color(3))
      bmp.draw_text(0, 90, 496, 24, "Статус: Друг подключился (#{Coop::Net.peer_ip})!")
    elsif Coop::Net.state == :listening
      @info_win.change_color(@info_win.text_color(14))
      bmp.draw_text(0, 90, 496, 24, "Статус: Сервер открыт, ждём подключения друга...")
    else
      @info_win.change_color(@info_win.text_color(2))
      bmp.draw_text(0, 90, 496, 24, "Ошибка: #{Coop::Net.last_error}")
    end
    if @editing
      @info_win.change_color(@info_win.text_color(6))
      label = @editing == :nick ? "Введите ник" : "Введите порт"
      bmp.draw_text(0, 122, 496, 24, "#{label}: #{@edit_buf}_ (Enter — ок, Esc — отмена)")
    else
      @info_win.change_color(@info_win.normal_color)
      bmp.draw_text(0, 122, 496, 24, "Друг может подключиться прямо сейчас или уже во время игры.")
    end
  end

  def update
    super
    if @editing
      handle_text_edit
    else
      if Graphics.frame_count % 15 == 0
        refresh_info
      end
    end
  end

  def handle_text_edit
    if Coop::KeyInput.trigger?(Coop::KeyInput::VK_ESCAPE)
      @editing = nil
      Coop::KeyInput.text_mode = false
      @cmd.activate
      refresh_info
    elsif Coop::KeyInput.trigger?(Coop::KeyInput::VK_RETURN)
      val = @edit_buf.strip
      if @editing == :nick && !val.empty?
        Coop::Config.set("nick", val)
      elsif @editing == :port && val.to_i > 0 && val.to_i <= 65535
        Coop::Config.set("port", val.to_i)
        Coop::Net.start_host(Coop::Config.port)
      end
      @editing = nil
      Coop::KeyInput.text_mode = false
      @cmd.refresh
      @cmd.activate
      refresh_info
    elsif Coop::KeyInput.trigger?(Coop::KeyInput::VK_BACK)
      @edit_buf = @edit_buf[0, @edit_buf.length - 1] unless @edit_buf.empty?
      refresh_info
    else
      ch = Coop::KeyInput.typed_chars
      if ch && !ch.empty?
        @edit_buf << ch if @edit_buf.length < 20
        refresh_info
      end
    end
  end

  def on_edit_nick
    @editing = :nick
    @edit_buf = Coop::Config.nick.dup
    Coop::KeyInput.text_mode = true
    @cmd.deactivate
    refresh_info
  end

  def on_edit_port
    @editing = :port
    @edit_buf = Coop::Config.port.to_s
    Coop::KeyInput.text_mode = true
    @cmd.deactivate
    refresh_info
  end

  def on_new_game
    DataManager.setup_new_game
    fadeout_all
    $game_map.autoplay
    SceneManager.goto(Scene_Map)
  end

  def on_continue
    SceneManager.call(Scene_Load)
  end

  def on_cancel
    Coop::Net.disconnect("")
    return_scene
  end

  def terminate
    Coop::KeyInput.text_mode = false
    super
  end
end

#==============================================================================
# ■ Сцена подключения Клиента (ввод IP друга из Radmin VPN)
#==============================================================================
class Window_CoopJoinCmd < Window_Command
  def initialize
    super((Graphics.width - 360) / 2, 200)
  end
  def window_width; 360; end
  def make_command_list
    add_command("Подключиться!", :connect)
    add_command("IP хоста: #{Coop::Config.host_ip}", :edit_ip)
    add_command("Порт: #{Coop::Config.port}", :edit_port)
    add_command("Ваш ник: #{Coop::Config.nick}", :edit_nick)
    add_command("Назад", :cancel)
  end
end

class Scene_CoopJoin < Scene_MenuBase
  def start
    super
    @info_win = Window_Base.new((Graphics.width - 520) / 2, 24, 520, 166)
    @cmd = Window_CoopJoinCmd.new
    @cmd.set_handler(:connect, method(:on_connect))
    @cmd.set_handler(:edit_ip, method(:on_edit_ip))
    @cmd.set_handler(:edit_port, method(:on_edit_port))
    @cmd.set_handler(:edit_nick, method(:on_edit_nick))
    @cmd.set_handler(:cancel, method(:on_cancel))
    @editing = nil
    @edit_buf = ""
    @status_msg = "Введите IP друга из Radmin VPN (или 127.0.0.1 для теста на одном ПК)."
    refresh_info
  end

  def refresh_info
    bmp = @info_win.contents
    bmp.clear
    @info_win.change_color(@info_win.system_color)
    bmp.draw_text(0, 0, 496, 24, "Подключение к другу (Кооп)")
    @info_win.change_color(@info_win.normal_color)
    bmp.draw_text(0, 30, 496, 24, "IP: #{Coop::Config.host_ip}   Порт: #{Coop::Config.port}   Ник: #{Coop::Config.nick}")
    if @editing
      @info_win.change_color(@info_win.text_color(6))
      lbl = @editing == :ip ? "IP (Ctrl+V вставить)" : (@editing == :port ? "Порт" : "Ник")
      bmp.draw_text(0, 68, 496, 24, "#{lbl}: #{@edit_buf}_")
      @info_win.change_color(@info_win.normal_color)
      bmp.draw_text(0, 96, 496, 24, "Enter — подтвердить, Esc — отмена")
    else
      @info_win.change_color(Coop::Net.last_error.empty? ? @info_win.normal_color : @info_win.text_color(2))
      msg = Coop::Net.last_error.empty? ? @status_msg : Coop::Net.last_error
      bmp.draw_text(0, 72, 496, 24, msg)
    end
  end

  def update
    super
    if @editing
      handle_text_edit
    elsif Coop::Net.client?
      if Coop::Net.connected?
        SceneManager.goto(Scene_CoopClientSetup)
      elsif Coop::Net.state == :idle
        @status_msg = Coop::Net.last_error
        @cmd.activate
        refresh_info
      elsif Graphics.frame_count % 10 == 0
        @status_msg = "Подключение к #{Coop::Config.host_ip}:#{Coop::Config.port}..."
        refresh_info
      end
    end
  end

  def handle_text_edit
    if Coop::KeyInput.trigger?(Coop::KeyInput::VK_ESCAPE)
      @editing = nil
      Coop::KeyInput.text_mode = false
      @cmd.activate
      refresh_info
    elsif Coop::KeyInput.trigger?(Coop::KeyInput::VK_RETURN)
      val = @edit_buf.strip
      if @editing == :ip && !val.empty?
        Coop::Config.set("host_ip", val)
      elsif @editing == :port && val.to_i > 0 && val.to_i <= 65535
        Coop::Config.set("port", val.to_i)
      elsif @editing == :nick && !val.empty?
        Coop::Config.set("nick", val)
      end
      @editing = nil
      Coop::KeyInput.text_mode = false
      @cmd.refresh
      @cmd.activate
      refresh_info
    elsif Coop::KeyInput.trigger?(Coop::KeyInput::VK_BACK)
      @edit_buf = @edit_buf[0, @edit_buf.length - 1] unless @edit_buf.empty?
      refresh_info
    elsif Coop::KeyInput.press?(Coop::KeyInput::VK_CONTROL) && Coop::KeyInput.trigger?(Coop::KeyInput::VK_V)
      clip = Coop::KeyInput.clipboard_text.gsub(/[\r\n\s]/, "")
      @edit_buf << clip[0, 32] unless clip.empty?
      refresh_info
    else
      ch = Coop::KeyInput.typed_chars
      if ch && !ch.empty?
        @edit_buf << ch if @edit_buf.length < 32
        refresh_info
      end
    end
  end

  def on_edit_ip
    @editing = :ip
    @edit_buf = Coop::Config.host_ip.dup
    Coop::KeyInput.text_mode = true
    @cmd.deactivate
    refresh_info
  end

  def on_edit_port
    @editing = :port
    @edit_buf = Coop::Config.port.to_s
    Coop::KeyInput.text_mode = true
    @cmd.deactivate
    refresh_info
  end

  def on_edit_nick
    @editing = :nick
    @edit_buf = Coop::Config.nick.dup
    Coop::KeyInput.text_mode = true
    @cmd.deactivate
    refresh_info
  end

  def on_connect
    @status_msg = "Подключение к #{Coop::Config.host_ip}:#{Coop::Config.port}..."
    if Coop::Net.connect_to(Coop::Config.host_ip, Coop::Config.port)
      @cmd.deactivate
    else
      @status_msg = Coop::Net.last_error
      @cmd.activate
    end
    refresh_info
  end

  def on_cancel
    Coop::Net.disconnect("")
    return_scene
  end

  def terminate
    Coop::KeyInput.text_mode = false
    super
  end
end

#==============================================================================
# ■ Сцена ожидания Хоста и выбора героя Клиента (быстрый класс / свой сейв)
#==============================================================================
class Window_CoopClientChoice < Window_Command
  def initialize
    super((Graphics.width - 380) / 2, 180)
    self.visible = false
    self.active = false
  end
  def window_width; 380; end
  def make_command_list
    add_command("Выбрать класс и к Хосту", :pick_class)
    add_command("Загрузить своего героя из сейва", :load_hero, DataManager.save_file_exists?)
    add_command("Отключиться", :disconnect)
  end
end

class Window_CoopOriginPick < Window_Command
  ORIGINS = [
    ["Рыцарь (универсал)", 2],
    ["Вор (ловкость/крит)", 3],
    ["Маг (чары)", 4],
    ["Клирик (лечение)", 5],
    ["Воин (сила)", 6],
    ["Храмовник (щит/стойкость)", 7],
    ["Охотник (дальний бой)", 8],
    ["Исследователь", 9],
    ["Мокомоко", 10]
  ]
  def initialize
    super((Graphics.width - 340) / 2, 130)
    self.visible = false
    self.active = false
  end
  def window_width; 340; end
  def make_command_list
    ORIGINS.each { |label, aid| add_command(label, :origin, true, aid) }
    add_command("Назад", :back)
  end
end

class Window_CoopSpawnPick < Window_Command
  def initialize
    @host_map_name = ""
    @bf_map = 0
    @bf_name = ""
    super((Graphics.width - 420) / 2, 175)
    self.visible = false
    self.active = false
  end
  def window_width; 420; end
  def configure(host_map_name, bf_map, bf_name)
    @host_map_name = host_map_name.to_s
    @bf_map = bf_map.to_i
    @bf_name = bf_name.to_s
    refresh
    select(0)
  end
  def make_command_list
    add_command("У друга (#{@host_map_name})", :near_host)
    add_command("На спавне (Комната краха)", :start_spawn)
    if @bf_map.to_i > 0
      add_command("У костра (#{@bf_name})", :bonfire, true)
    else
      add_command("У костра (пока нет костра)", :bonfire, false)
    end
    add_command("Назад", :back)
  end
end

class Scene_CoopClientSetup < Scene_MenuBase
  def start
    super
    $coop_client_loading_hero = false
    @info = Window_Base.new((Graphics.width - 520) / 2, 24, 520, 120)
    @choice = Window_CoopClientChoice.new
    @choice.set_handler(:pick_class, method(:on_pick_class))
    @choice.set_handler(:load_hero, method(:on_load_hero))
    @choice.set_handler(:disconnect, method(:on_disconnect))

    @origins = Window_CoopOriginPick.new
    @origins.set_handler(:origin, method(:on_origin_ok))
    @origins.set_handler(:back, method(:on_origin_back))

    @spawn_pick = Window_CoopSpawnPick.new
    @spawn_pick.set_handler(:near_host, method(:on_spawn_ok))
    @spawn_pick.set_handler(:start_spawn, method(:on_spawn_ok))
    @spawn_pick.set_handler(:bonfire, method(:on_spawn_ok))
    @spawn_pick.set_handler(:back, method(:on_spawn_back))

    @pending_origin_aid = 2
    @pending_spawn_loaded = false
    @entered = false
    if $coop_client_hero_ready && Coop::State.pending_hello
      $coop_client_hero_ready = false
      @entered = true
      @pending_spawn_loaded = true
      refresh_status
      open_spawn_picker(Coop::State.pending_hello)
    else
      $coop_client_hero_ready = false
      refresh_status
    end
  end

  def open_spawn_picker(hello)
    hname = (hello && hello["host_map_name"]) ? hello["host_map_name"].to_s : "Мир Хоста"
    bf_m = hello ? hello["bonfire_map"].to_i : 0
    bf_n = hello ? hello["bonfire_name"].to_s : ""
    if bf_m <= 0 && @pending_spawn_loaded && $game_variables && $game_variables[31].to_i > 0
      bf_m = $game_variables[31].to_i
      bf_n = Coop::State.current_map_name(bf_m)
    end
    @spawn_pick.configure(hname, bf_m, bf_n)
    @spawn_pick.show.activate
  end

  def refresh_status
    bmp = @info.contents
    bmp.clear
    @info.change_color(@info.system_color)
    bmp.draw_text(0, 0, 496, 24, "Лобби подключения к Хосту (#{Coop::Net.peer_ip})")
    @info.change_color(@info.normal_color)
    hello = Coop::State.pending_hello
    if !Coop::Net.connected?
      @info.change_color(@info.text_color(2))
      bmp.draw_text(0, 34, 496, 24, "Соединение разорвано: #{Coop::Net.last_error}")
    elsif hello && hello["in_game"]
      @info.change_color(@info.text_color(3))
      hlv = [hello["host_lv"].to_i, 1].max
      clv = [(hlv / 2), 1].max
      bmp.draw_text(0, 34, 496, 24, "Хост: #{hello['host_map_name']} (Ур. #{hlv}, ваш старт: Ур. #{clv})")
      @info.change_color(@info.normal_color)
      bmp.draw_text(0, 62, 496, 24, "Выберите, как войти в мир Хоста:")
    else
      @info.change_color(@info.text_color(14))
      bmp.draw_text(0, 34, 496, 24, "Ожидание: пока Хост начнёт Новую игру или загрузит сейв...")
      bmp.draw_text(0, 62, 496, 24, "Нажмите Esc чтобы отключиться.")
    end
  end

  def update
    super
    unless Coop::Net.connected?
      refresh_status if Graphics.frame_count % 15 == 0
      if Input.trigger?(:B)
        Coop::Net.disconnect("", true)
        SceneManager.goto(Scene_Title)
      end
      return
    end
    hello = Coop::State.pending_hello
    if !hello || !hello["in_game"]
      if Input.trigger?(:B)
        on_disconnect
      end
      refresh_status if Graphics.frame_count % 20 == 0
      return
    end
    unless @entered
      @entered = true
      if !hello["intro_done"]
        # Новая игра у Хоста — заходим с начала вместе!
        Coop::State.pending_hello = nil
        DataManager.setup_new_game
        Coop::State.apply_hello_state(hello)
        Coop::State.in_world = true
        $game_map.autoplay
        SceneManager.goto(Scene_Map)
        return
      end
      refresh_status
      @choice.show.activate
    end
  end

  def on_pick_class
    @choice.hide.deactivate
    @origins.show.activate
  end

  def on_origin_back
    @origins.hide.deactivate
    @choice.show.activate
  end

  def on_origin_ok
    @pending_origin_aid = @origins.current_ext.to_i
    @pending_spawn_loaded = false
    @origins.hide.deactivate
    open_spawn_picker(Coop::State.pending_hello)
  end

  def on_spawn_back
    @spawn_pick.hide.deactivate
    if @pending_spawn_loaded
      @pending_spawn_loaded = false
      @choice.show.activate
    else
      @origins.show.activate
    end
  end

  def on_spawn_ok
    sym = @spawn_pick.current_symbol
    hello = Coop::State.pending_hello || {}
    Coop::State.pending_hello = nil
    unless @pending_spawn_loaded
      DataManager.setup_new_game
      Coop::State.apply_hello_state(hello)
      half_lv = [(hello["host_lv"].to_i / 2), 1].max
      Coop::State.setup_client_hero(@pending_origin_aid, Coop::Config.nick, half_lv)
    else
      Coop::State.apply_hello_state(hello)
    end

    # Если у Хоста уже открыт костёр — передаём его на случай смерти друга
    h_bf_m = hello["bonfire_map"].to_i
    if h_bf_m > 0 && ((!@pending_spawn_loaded && sym != :start_spawn) || $game_variables[31].to_i <= 0 || sym == :bonfire)
      Coop::State.apply_bonfire_vars(h_bf_m, hello["bonfire_x"].to_i, hello["bonfire_y"].to_i)
    end

    if sym == :start_spawn
      tmap, tx, ty = 1, 20, 60
    elsif sym == :bonfire
      if h_bf_m > 0
        tmap = h_bf_m
        tx = hello["bonfire_x"].to_i
        ty = hello["bonfire_y"].to_i
      else
        tmap = [$game_variables[31].to_i, 1].max
        tx = $game_variables[29].to_i
        ty = $game_variables[30].to_i
      end
    else
      tmap = [hello["host_map"].to_i, 1].max
      tx = hello["host_x"].to_i
      ty = hello["host_y"].to_i
      if Coop::State.intro_map?(tmap) || (tmap == 49 && tx == 25 && ty == 66)
        tmap, tx, ty = 1, 20, 60
      end
    end

    Coop::State.in_world = true
    Coop::State.mark_intro_done
    Coop::State.send_hero_sync
    $game_map.setup(tmap)
    $game_player.moveto(tx, ty)
    Coop::State.ensure_player_visible
    $game_map.autoplay
    SceneManager.goto(Scene_Map)
  end

  def on_load_hero
    $coop_client_loading_hero = true
    SceneManager.call(Scene_Load)
  end

  def on_disconnect
    Coop::Net.disconnect("", true)
    SceneManager.goto(Scene_Title)
  end
end

class Scene_Load < Scene_File
  alias coop_load_on_ok on_savefile_ok
  def on_savefile_ok
    if $coop_client_loading_hero && Coop::Net.client? && Coop::State.pending_hello
      if DataManager.load_game(@index)
        $coop_client_loading_hero = false
        $coop_client_hero_ready = true
        Sound.play_load
        $game_system.on_after_load
        SceneManager.return
      else
        Sound.play_buzzer
      end
      return
    end
    $coop_client_loading_hero = false
    coop_load_on_ok
  end
end

#==============================================================================
# ■ Внутриигровое меню настроек коопа (F8)
#==============================================================================
class Window_CoopPauseCmd < Window_Command
  def initialize
    super((Graphics.width - 390) / 2, 100)
  end
  def window_width; 390; end
  def visible_line_number; 12; end
  def make_command_list
    unless Coop::Net.active?
      add_command("Открыть сервер (стать Хостом)", :start_host)
      add_command("Подключиться (#{Coop::Config.host_ip})", :start_join)
    end
    add_command("Обмен с другом (Трейд)", :trade, Coop::Net.connected?)
    add_command("Вызвать на дуэль (PvP)", :pvp_duel, Coop::Net.connected?)
    pvp_s = (defined?(Coop::PvP) && Coop::PvP.enabled?) ? "ВКЛ" : "ВЫКЛ"
    pvp_p = (defined?(Coop::PvP) && Coop::PvP.peer_enabled?) ? "ВКЛ" : "ВЫКЛ"
    add_command("Режим PvP: #{pvp_s} (Друг: #{pvp_p})", :toggle_pvp)
    add_command("Телепортироваться к другу (F6)", :tp, Coop::Net.connected?)
    can_join_bat = Coop::Net.connected? && (Coop::Battle.invite_pending != nil || Coop::State.remote_pos["in_battle"] == true)
    add_command("Вступить в бой к другу (F5)", :join_bat, can_join_bat)
    dlg_m = case Coop::Config.get("sync_dialogues")
    when "2" then "Окно"
    when "0" then "ВЫКЛ"
    else "Субтитры"
    end
    add_command("Диалоги NPC: #{dlg_m}", :toggle_dlg)
    add_command("История диалогов", :dlg_hist)
    aj = Coop::Config.bool?("auto_join_battle") ? "ВКЛ" : "ВЫКЛ"
    add_command("Авто-вход в бой: #{aj}", :toggle_aj)
    sn = Coop::Config.bool?("sync_sen") ? "ВКЛ" : "ВЫКЛ"
    add_command("Общий СЕН (рассудок): #{sn}", :toggle_sen)
    hd = Coop::Config.bool?("show_hud") ? "ВКЛ" : "ВЫКЛ"
    add_command("Интерфейс HUD (справа): #{hd}", :toggle_hud)
    ts = Coop::Config.bool?("show_toasts") ? "ВКЛ" : "ВЫКЛ"
    add_command("Действия друга (слева): #{ts}", :toggle_toasts)
    add_command("Пересинхронизировать сюжет", :resync, Coop::Net.connected?)
    add_command("Отключиться от коопа", :disconnect, Coop::Net.active?)
    add_command("Закрыть", :cancel)
  end
end

class Scene_CoopMenu < Scene_MenuBase
  def start
    super
    @info = Window_Base.new((Graphics.width - 440) / 2, 16, 440, 76)
    @cmd = Window_CoopPauseCmd.new
    @cmd.set_handler(:start_host, method(:on_start_host))
    @cmd.set_handler(:start_join, method(:on_start_join))
    @cmd.set_handler(:trade, method(:on_trade))
    @cmd.set_handler(:pvp_duel, method(:on_pvp_duel))
    @cmd.set_handler(:toggle_pvp, method(:on_toggle_pvp))
    @cmd.set_handler(:tp, method(:on_tp))
    @cmd.set_handler(:join_bat, method(:on_join_bat))
    @cmd.set_handler(:toggle_dlg, method(:on_toggle_dlg))
    @cmd.set_handler(:dlg_hist, method(:on_dlg_hist))
    @cmd.set_handler(:toggle_aj, method(:on_toggle_aj))
    @cmd.set_handler(:toggle_sen, method(:on_toggle_sen))
    @cmd.set_handler(:toggle_hud, method(:on_toggle_hud))
    @cmd.set_handler(:toggle_toasts, method(:on_toggle_toasts))
    @cmd.set_handler(:resync, method(:on_resync))
    @cmd.set_handler(:disconnect, method(:on_disconnect))
    @cmd.set_handler(:cancel, method(:return_scene))
    refresh_info
  end

  def refresh_info
    bmp = @info.contents
    bmp.clear
    role_s = Coop::Net.host? ? "Хост" : (Coop::Net.client? ? "Клиент" : "Офлайн")
    st_s = if Coop::Net.connected?
      "На связи (#{Coop::Net.peer_ip})"
    elsif Coop::Net.reconnecting?
      "Переподключение к Хосту..."
    elsif Coop::Net.host?
      "Ожидание подключения"
    else
      "Отключён"
    end
    bmp.draw_text(0, 0, 416, 24, "Кооп-меню [#{role_s}] — #{st_s}")
    ips = Coop::Net.local_ipv4s
    bmp.draw_text(0, 26, 416, 24, "Ваши IP: #{ips.empty? ? '127.0.0.1' : ips.join(', ')} : #{Coop::Config.port}")
  end

  def on_start_host
    if Coop::Net.start_host(Coop::Config.port)
      Coop::HUD.toast("Сервер открыт (порт #{Coop::Config.port})")
    else
      Coop::HUD.toast("Ошибка сервера: #{Coop::Net.last_error}")
    end
    return_scene
  end

  def on_start_join
    if Coop::Net.connect_to(Coop::Config.host_ip, Coop::Config.port)
      Coop::HUD.toast("Подключение к #{Coop::Config.host_ip}...")
    else
      Coop::HUD.toast("Ошибка: #{Coop::Net.last_error}")
    end
    return_scene
  end

  def on_trade
    return_scene
    Coop::Trade.start_trade if defined?(Coop::Trade)
  end

  def on_pvp_duel
    return_scene
    Coop::PvP.challenge_duel if defined?(Coop::PvP)
  end

  def on_toggle_pvp
    Coop::PvP.toggle_enabled if defined?(Coop::PvP)
    @cmd.refresh
    @cmd.activate
  end

  def on_toggle_dlg
    cur = Coop::Config.get("sync_dialogues")
    nxt = cur == "1" ? "2" : (cur == "2" ? "0" : "1")
    Coop::Config.set("sync_dialogues", nxt)
    @cmd.refresh
    @cmd.activate
  end

  def on_dlg_hist
    SceneManager.call(Scene_CoopDlgHistory) if defined?(Scene_CoopDlgHistory)
  end

  def on_tp
    return_scene
    Coop::MapSync.teleport_to_partner
  end

  def on_join_bat
    return_scene
    Coop::Battle.handle_f5_hotkey
  end

  def on_toggle_aj
    Coop::Config.set("auto_join_battle", Coop::Config.bool?("auto_join_battle") ? "0" : "1")
    @cmd.refresh
    @cmd.activate
  end

  def on_toggle_sen
    Coop::Config.set("sync_sen", Coop::Config.bool?("sync_sen") ? "0" : "1")
    @cmd.refresh
    @cmd.activate
  end

  def on_toggle_hud
    Coop::Config.set("show_hud", Coop::Config.bool?("show_hud") ? "0" : "1")
    @cmd.refresh
    @cmd.activate
  end

  def on_toggle_toasts
    Coop::Config.set("show_toasts", Coop::Config.bool?("show_toasts") ? "0" : "1")
    @cmd.refresh
    @cmd.activate
  end

  def on_resync
    if Coop::Net.host?
      Coop::State.send_hello_state
    else
      Coop::Net.send_msg("REQ_RESYNC")
    end
    Coop::State.send_hero_sync
    Coop::HUD.toast("Синхронизация сюжета выполнена")
    return_scene
  end

  def on_disconnect
    Coop::Net.disconnect("Выход из коопа")
    return_scene
  end
end
