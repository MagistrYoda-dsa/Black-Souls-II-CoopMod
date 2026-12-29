# encoding: utf-8
#==============================================================================
# ■ CoopMod/03_map_sync.rb — Отображение друга на карте, индикатор дистанции и телепорт
#==============================================================================

class Game_RemotePlayer < Game_Character
  attr_reader :remote_name
  attr_reader :remote_in_battle

  def initialize
    super
    @through = true
    @priority_type = 1
    @walk_anime = true
    @step_anime = false
    @move_speed = 4
    @transparent = true
    @visible_on_map = false
    @target_x = 0
    @target_y = 0
    @remote_name = "Напарник"
    @remote_in_battle = false
    @last_map_id = 0
  end

  def visible_on_current_map?
    return false unless Coop::Net.connected? && Coop::State.in_world?
    rp = Coop::State.remote_pos
    mid = rp["map_id"].to_i
    mid > 0 && $game_map && mid == $game_map.map_id
  end

  def update
    sync_from_remote
    if @transparent
      @visible_on_map = false
      return
    end
    update_glide
    @stop_count = moving? ? 0 : (@stop_count + 1)
    update_animation
  end

  def sync_from_remote
    unless visible_on_current_map?
      @transparent = true
      @visible_on_map = false
      return
    end
    rp = Coop::State.remote_pos
    tx = rp["x"].to_i
    ty = rp["y"].to_i
    dir = rp["dir"].to_i
    dir = 2 unless [2, 4, 6, 8].include?(dir)

    @remote_name = rp["name"].to_s
    @remote_in_battle = (rp["in_battle"] == true)
    @character_name = rp["char_name"].to_s
    @character_index = rp["char_index"].to_i
    @direction = dir
    @opacity = @remote_in_battle ? 165 : 255

    if !@visible_on_map || @last_map_id != $game_map.map_id ||
       (tx - @real_x).abs > 5.0 || (ty - @real_y).abs > 5.0
      rx = rp.key?("rx") ? (rp["rx"].to_i / 256.0) : tx.to_f
      ry = rp.key?("ry") ? (rp["ry"].to_i / 256.0) : ty.to_f
      @x = tx
      @y = ty
      @real_x = rx
      @real_y = ry
      @visible_on_map = true
      @last_map_id = $game_map.map_id
    end
    @target_x = rp.key?("rx") ? (rp["rx"].to_i / 256.0) : tx.to_f
    @target_y = rp.key?("ry") ? (rp["ry"].to_i / 256.0) : ty.to_f
    @x = tx
    @y = ty
    @transparent = false
  end

  def moving?
    (@real_x - @target_x).abs > 0.02 || (@real_y - @target_y).abs > 0.02
  end

  def update_glide
    dx = @target_x - @real_x
    dy = @target_y - @real_y
    dist = Math.hypot(dx, dy)
    if dist < 0.02 || dist > 4.0
      @real_x = @target_x
      @real_y = @target_y
      return
    end
    spd = [dist * 0.45, 0.10].max
    step = [spd, dist].min
    @real_x += (dx / dist) * step
    @real_y += (dy / dist) * step
  end
end

class Sprite_RemotePlayer < Sprite_Character
  def initialize(viewport, character)
    @name_sprite = Sprite.new(viewport)
    @name_sprite.z = 190
    @last_label = nil
    super(viewport, character)
  end

  def dispose
    if @name_sprite
      @name_sprite.bitmap.dispose if @name_sprite.bitmap && !@name_sprite.bitmap.disposed?
      @name_sprite.dispose
      @name_sprite = nil
    end
    super
  end

  def update
    super
    return unless @name_sprite
    if !self.visible || @character.transparent || @character.character_name.to_s.empty?
      @name_sprite.visible = false
      return
    end
    @name_sprite.visible = true
    label = @character.remote_in_battle ? "#{@character.remote_name} [В БОЮ]" : @character.remote_name
    if label != @last_label
      @last_label = label
      @name_sprite.bitmap.dispose if @name_sprite.bitmap && !@name_sprite.bitmap.disposed?
      bmp = Bitmap.new(180, 22)
      bmp.font.size = 14
      bmp.font.bold = true
      bmp.font.outline = true
      bmp.font.color = @character.remote_in_battle ? Color.new(255, 120, 120) : Color.new(130, 225, 255)
      bmp.draw_text(0, 0, 180, 22, label, 1)
      @name_sprite.bitmap = bmp
      @name_sprite.ox = 90
      @name_sprite.oy = 20
    end
    @name_sprite.x = self.x
    @name_sprite.y = self.y - 40
  end
end

module Coop
  module MapSync
    @last_sent = nil
    @tick = 0

    def self.send_position(force = false)
      return unless Coop::Net.connected? && Coop::State.in_world?
      return unless $game_map && $game_player
      actor = Coop::State.local_hero_actor
      in_bat = ($game_party && $game_party.in_battle) || SceneManager.scene_is?(Scene_Battle)
      cname = $game_player.character_name.to_s
      cidx  = $game_player.character_index.to_i
      if cname.empty? && actor
        cname = actor.character_name.to_s
        cidx  = actor.character_index.to_i
      end
      rx = ($game_player.real_x * 256).round
      ry = ($game_player.real_y * 256).round
      payload = {
        "map_id" => $game_map.map_id,
        "map_name" => Coop::State.current_map_name,
        "x" => $game_player.x,
        "y" => $game_player.y,
        "rx" => rx,
        "ry" => ry,
        "dir" => $game_player.direction,
        "char_name" => cname,
        "char_index" => cidx,
        "name" => Coop::Config.nick,
        "hp" => (actor ? actor.hp : 0),
        "mhp" => (actor ? actor.mhp : 1),
        "mp" => (actor ? actor.mp : 0),
        "mmp" => (actor ? actor.mmp : 0),
        "lv" => (actor ? actor.level : 1),
        "in_battle" => !!in_bat
      }
      @tick += 1
      moving = $game_player.moving?
      major_changed = @last_sent.nil? ||
                      @last_sent["map_id"] != payload["map_id"] ||
                      @last_sent["dir"] != payload["dir"] ||
                      @last_sent["char_name"] != payload["char_name"] ||
                      @last_sent["in_battle"] != payload["in_battle"] ||
                      @last_sent["hp"] != payload["hp"] ||
                      (@last_sent["x"] != payload["x"] || @last_sent["y"] != payload["y"])
      sub_changed = payload != @last_sent
      if force || major_changed || sub_changed || @tick >= 45
        @last_sent = payload.dup
        @tick = 0
        Coop::Net.send_msg("POS", payload)
      end
    end

    def self.teleport_to_partner
      return unless Coop::Net.connected? && Coop::State.in_world?
      unless SceneManager.scene_is?(Scene_Map)
        Coop::HUD.toast("Телепорт возможен только на карте")
        return
      end
      if $game_message.busy? || ($game_map && $game_map.interpreter.running?)
        Coop::HUD.toast("Нельзя телепортироваться во время кат-сцены")
        return
      end
      rp = Coop::State.remote_pos
      mid = rp["map_id"].to_i
      if mid <= 0
        Coop::HUD.toast("Позиция напарника ещё не получена")
        return
      end
      $game_player.reserve_transfer(mid, rp["x"].to_i, rp["y"].to_i, rp["dir"].to_i)
      Coop::HUD.toast("Телепорт к напарнику (#{rp['map_name']})")
    end

    def self.host_controls_events?
      Coop::Net.client? && Coop::Net.connected? && Coop::State.in_world? &&
        $game_map && Coop::State.remote_pos["map_id"].to_i == $game_map.map_id &&
        !($game_party && $game_party.in_battle)
    end

    def self.register_handlers
      Coop::Net.on("POS") do |msg|
        rp = Coop::State.remote_pos
        old_map = rp["map_id"].to_i
        old_bat = (rp["in_battle"] == true)
        %w(map_id map_name x y rx ry dir char_name char_index name hp mhp mp mmp lv in_battle).each do |k|
          rp[k] = msg[k] if msg.key?(k)
        end
        new_map = rp["map_id"].to_i
        if old_map > 0 && new_map > 0 && old_map != new_map && Coop::State.in_world?
          Coop::HUD.toast("#{rp['name']} перешёл в: #{rp['map_name']}") if defined?(Coop::HUD)
        end
        if !old_bat && rp["in_battle"] == true && Coop::State.in_world? && !SceneManager.scene_is?(Scene_Battle)
          Coop::HUD.toast("#{rp['name']} вступил в бой! [F5] — присоединиться") if defined?(Coop::HUD)
        elsif old_bat && rp["in_battle"] == false && defined?(Coop::Battle)
          Coop::Battle.clear_invite_pending
        end
      end

      Coop::Net.on("MAP_SE") do |msg|
        next unless $game_map && msg["m"].to_i == $game_map.map_id && SceneManager.scene_is?(Scene_Map)
        nm = msg["n"].to_s
        next if nm.empty?
        Audio.se_play("Audio/SE/" + nm, [[msg["v"].to_i, 0].max, 100].min, [[msg["p"].to_i, 50].max, 150].min) rescue nil
      end

      Coop::Net.on("MAP_ANIM") do |msg|
        next unless $game_map && msg["m"].to_i == $game_map.map_id && SceneManager.scene_is?(Scene_Map)
        cid = msg["c"].to_i
        aid = msg["a"].to_i
        next if aid <= 0
        ch = (cid < 0) ? $coop_remote_player : $game_map.events[cid]
        ch.animation_id = aid if ch
      end

      Coop::Net.on("MAP_BAL") do |msg|
        next unless $game_map && msg["m"].to_i == $game_map.map_id && SceneManager.scene_is?(Scene_Map)
        cid = msg["c"].to_i
        bid = msg["b"].to_i
        next if bid <= 0
        ch = (cid < 0) ? $coop_remote_player : $game_map.events[cid]
        ch.balloon_id = bid if ch
      end

      Coop::Net.on("EV_POS") do |msg|
        next unless Coop::Net.client? && $game_map && msg["m"].to_i == $game_map.map_id && SceneManager.scene_is?(Scene_Map)
        (msg["e"] || []).each do |eid, ex, ey, edir, etr|
          ev = $game_map.events[eid.to_i]
          next unless ev
          tx = ex.to_i
          ty = ey.to_i
          if ev.x != tx || ev.y != ty
            dist = (ev.x - tx).abs + (ev.y - ty).abs
            rdist = (ev.real_x - tx).abs + (ev.real_y - ty).abs
            if dist <= 2 && rdist <= 3.0
              ev.instance_variable_set(:@x, tx)
              ev.instance_variable_set(:@y, ty)
            else
              ev.moveto(tx, ty)
            end
          end
          ev.set_direction(edir.to_i) if edir.to_i > 0
          ev.instance_variable_set(:@transparent, etr.to_i == 1) unless etr.nil?
        end
      end
    end

    def self.send_moving_events
      return unless Coop::Net.host? && Coop::Net.connected? && Coop::State.in_world? && $game_map
      return if $game_party && $game_party.in_battle
      return unless Coop::State.remote_pos["map_id"].to_i == $game_map.map_id
      @ev_sync_tick = (@ev_sync_tick || 0) + 1
      return if @ev_sync_tick < 4
      @ev_sync_tick = 0
      @ev_full_tick = (@ev_full_tick || 0) + 1
      force_all = (@ev_full_tick >= 10) || (@ev_last_map != $game_map.map_id)
      @ev_full_tick = 0 if @ev_full_tick >= 10
      if @ev_last_map != $game_map.map_id
        @ev_last_map = $game_map.map_id
        @ev_last_state = {}
      end
      @ev_last_state ||= {}
      arr = []
      $game_map.events.each do |eid, ev|
        next unless ev && !ev.instance_variable_get(:@erased)
        mt = ev.instance_variable_get(:@move_type).to_i
        is_sym = ev.respond_to?(:active_symbol_encount?) && ev.active_symbol_encount?
        next unless mt == 2 || mt == 3 || is_sym
        next if ev.character_name.to_s.empty? && !ev.transparent
        st = [eid, ev.x, ev.y, ev.direction, ev.transparent ? 1 : 0]
        if force_all || @ev_last_state[eid] != st
          @ev_last_state[eid] = st
          arr << st
        end
      end
      return if arr.empty?
      Coop::Net.send_msg("EV_POS", { "m" => $game_map.map_id, "e" => arr })
    end
  end
end

Coop::MapSync.register_handlers

$coop_remote_player = Game_RemotePlayer.new

class Spriteset_Map
  alias coop_map_create_characters create_characters
  def create_characters
    coop_map_create_characters
    $coop_remote_player ||= Game_RemotePlayer.new
    @character_sprites.push(Sprite_RemotePlayer.new(@viewport1, $coop_remote_player))
  end

  alias coop_map_update update
  def update
    Coop::Net.poll_recv if Coop::Net.connected?
    $coop_remote_player.update if $coop_remote_player
    coop_map_update
  end
end

class Game_Event < Game_Character
  alias coop_flame_update_self_mv update_self_movement
  def update_self_movement
    if Coop::MapSync.host_controls_events?
      is_sym = respond_to?(:active_symbol_encount?) && active_symbol_encount?
      return if @move_type == 2 || @move_type == 3 || is_sym
    end
    coop_flame_update_self_mv
  end

  if method_defined?(:update_symbol_reaction)
    alias coop_sym_update_reaction update_symbol_reaction
    def update_symbol_reaction
      if Coop::MapSync.host_controls_events?
        @forming = false
        return
      end
      coop_sym_update_reaction
    end
  end
end

class Game_Interpreter
  if method_defined?(:adv_self_switches)
    alias coop_adv_self_switches adv_self_switches
    def adv_self_switches(map_id, event_id, channel, value)
      if map_id == "all" && Coop::Net.connected?
        Coop::State.without_broadcast { coop_adv_self_switches(map_id, event_id, channel, value) }
      else
        coop_adv_self_switches(map_id, event_id, channel, value)
      end
    end
  end

  alias coop_map_cmd_201 command_201
  def command_201
    target_mid = (@params && @params[0] == 0) ? @params[1].to_i : ($game_variables && @params ? $game_variables[@params[1].to_i].to_i : 0)
    if Coop::Net.connected? && Coop::State.in_world? && !Coop::State.suppress? &&
       target_mid > 0 && Coop::State.ending_map?(target_mid) && !Coop::State.ending_map?
      Coop::Net.send_msg("ENDING_NOTICE", { "m" => target_mid, "name" => Coop::State.current_map_name(target_mid) })
    end
    coop_map_cmd_201
  end

  alias coop_map_cmd_117 command_117
  def command_117
    ce_id = @params ? @params[0].to_i : 0
    ce = ($data_common_events && ce_id > 0) ? $data_common_events[ce_id] : nil
    nm = ce ? ce.name.to_s : ""
    is_h = !nm.empty? && (nm.start_with?("シーン：") || nm =~ /強姦|和姦|奉仕|青姦|凌辱|レイプ|性交|逆強姦|隠姦|妊|催淫|エッチ|出産|処女|絶頂|オナニー/)
    if ce_id == 201 && Coop::Net.connected? && Coop::State.in_world?
      if Coop::Net.host?
        Coop::State.mark_ng_plus_started
        Coop::Net.send_msg("NG_PLUS", {})
      end
      Coop::State.without_broadcast { coop_map_cmd_117 }
    elsif ce_id == 198
      hero = Coop::State.local_hero_actor
      saved_nm = hero ? hero.name.to_s : ""
      coop_map_cmd_117
      if hero && !saved_nm.empty? && $game_actors
        $game_actors[70].name = saved_nm if $game_actors[70] && $game_actors[70].name.to_s.empty?
        hero.name = "" if hero.id != 1
        Coop::State.send_hero_sync if Coop::Net.connected? && Coop::State.in_world?
      end
    elsif ce_id == 199
      hero = Coop::State.local_hero_actor
      coop_map_cmd_117
      if hero && $game_actors && hero.name.to_s.empty?
        mem = $game_actors[70] ? $game_actors[70].name.to_s : ""
        mem = Coop::Config.nick if mem.empty?
        hero.name = mem unless mem.empty?
        Coop::State.send_hero_sync if Coop::Net.connected? && Coop::State.in_world?
      end
    elsif is_h && Coop::Net.connected? && Coop::State.in_world?
      verb = (nm =~ /強姦|凌辱|レイプ|逆強姦/) ? "надругается" : "совокупляется"
      Coop::Net.send_msg("H_ACT", { "nick" => Coop::Config.nick, "verb" => verb })
      begin
        coop_map_cmd_117
      ensure
        Coop::Net.send_msg("H_END", {}) if Coop::Net.connected?
      end
    else
      coop_map_cmd_117
    end
  end

  alias coop_map_cmd_250 command_250
  def command_250
    coop_map_cmd_250
    if Coop::Net.connected? && Coop::State.in_world? && !Coop::State.suppress? &&
       SceneManager.scene_is?(Scene_Map) && $game_map && self == $game_map.interpreter &&
       !($game_party && $game_party.in_battle)
      se = @params[0]
      if se.respond_to?(:name) && !se.name.to_s.empty?
        Coop::Net.send_msg("MAP_SE", { "m" => $game_map.map_id, "n" => se.name.to_s, "v" => se.volume.to_i, "p" => se.pitch.to_i })
      end
    end
  end

  alias coop_map_cmd_212 command_212
  def command_212
    coop_map_cmd_212
    if Coop::Net.connected? && Coop::State.in_world? && !Coop::State.suppress? &&
       SceneManager.scene_is?(Scene_Map) && $game_map && self == $game_map.interpreter &&
       !($game_party && $game_party.in_battle)
      cid = @params[0].to_i
      aid = @params[1].to_i
      cid = @event_id.to_i if cid == 0
      Coop::Net.send_msg("MAP_ANIM", { "m" => $game_map.map_id, "c" => cid, "a" => aid }) if aid > 0
    end
  end

  alias coop_map_cmd_213 command_213
  def command_213
    coop_map_cmd_213
    if Coop::Net.connected? && Coop::State.in_world? && !Coop::State.suppress? &&
       SceneManager.scene_is?(Scene_Map) && $game_map && self == $game_map.interpreter &&
       !($game_party && $game_party.in_battle)
      cid = @params[0].to_i
      bid = @params[1].to_i
      cid = @event_id.to_i if cid == 0
      Coop::Net.send_msg("MAP_BAL", { "m" => $game_map.map_id, "c" => cid, "b" => bid }) if bid > 0
    end
  end
end

class Scene_Map < Scene_Base
  alias coop_scenemap_start start
  def start
    was_in_world = Coop::State.in_world?
    coop_scenemap_start
    Coop::KeyInput.text_mode = false unless Coop::HUD.chat_open?
    Coop::State.in_world = true
    Coop::State.check_intro_transition
    if Coop::Net.host? && Coop::Net.connected? && !was_in_world && !Coop::State.in_intro?
      Coop::State.send_hello_state
    end
    Coop::MapSync.send_position(true)
    Coop::State.send_hero_sync
  end

  alias coop_scenemap_update update
  def update
    if Coop::Net.active? && Coop::State.in_world?
      Coop::KeyInput.text_mode = false unless Coop::HUD.chat_open?
      if $game_system && $game_system.menu_disabled && $game_map && !$game_map.interpreter.running? &&
         !($game_message && $game_message.busy?) && !Coop::State.in_intro? &&
         !($game_switches && $game_switches[947])
        $game_system.menu_disabled = false
      end
    end
    coop_scenemap_update
    Coop::State.check_intro_transition
    Coop::MapSync.send_position(false)
    Coop::MapSync.send_moving_events
  end
end
