# encoding: utf-8
#==============================================================================
# ■ CoopMod/08_pvp.rb — PvP-режим и пошаговые ATB-дуэли в боевой системе BS2
#==============================================================================

class Game_PvpEnemy < Game_Enemy
  attr_reader :pvp_slot_id

  def initialize(slot_id)
    @pvp_slot_id = slot_id
    super(0, 1)
    act = pvp_actor
    @original_name = act ? act.name.to_s : "Соперник"
    @original_name = "Соперник" if @original_name.empty?
    @screen_x = Graphics.width / 2
    @screen_y = 295
    @hp = act ? [act.hp, 1].max : 100
    @mp = act ? act.mp : 0
    @tp = act ? act.tp : 0
  end

  def pvp_actor
    $game_actors ? $game_actors[@pvp_slot_id] : nil
  end

  def char_name
    act = pvp_actor
    act ? act.character_name.to_s : ""
  end

  def char_index
    act = pvp_actor
    act ? act.character_index.to_i : 0
  end

  def name
    @original_name
  end

  def feature_objects
    act = pvp_actor
    (act ? act.feature_objects : []) + states
  end

  def param_base(param_id)
    act = pvp_actor
    return 50 unless act
    cov = act.respond_to?(:coop_cov_extra_param) ? act.coop_cov_extra_param(param_id) : 0
    act.param_base(param_id) + act.param_plus(param_id) + cov
  end

  def dif_rate(_param_id)
    1.0
  end

  def atk_animation_id1
    act = pvp_actor
    act ? act.atk_animation_id1 : 1
  end

  def atk_animation_id2
    act = pvp_actor
    act ? act.atk_animation_id2 : 0
  end

  def exp; 0; end
  def gold; 0; end
  def make_drop_items; []; end
  def make_actions; end
end

class Sprite_Battler < Sprite_Base
  alias coop_pvp_update_bitmap update_bitmap
  def update_bitmap
    if @battler.is_a?(Game_PvpEnemy)
      key = [@battler.char_name, @battler.char_index]
      if @coop_pvp_key != key || self.bitmap.nil? || self.bitmap.disposed?
        @coop_pvp_key = key
        @coop_pvp_bmp.dispose if @coop_pvp_bmp && !@coop_pvp_bmp.disposed?
        @coop_pvp_bmp = build_pvp_battler_bitmap(@battler.char_name, @battler.char_index)
        self.bitmap = @coop_pvp_bmp
        init_visibility
      end
      return
    end
    coop_pvp_update_bitmap
  end

  def build_pvp_battler_bitmap(cname, cidx)
    bmp = Bitmap.new(160, 160)
    # Лёгкая тень под ногами
    (0..10).each do |dy|
      w = (46 * Math.sqrt(1.0 - (dy / 11.0) ** 2)).to_i
      bmp.fill_rect(80 - w, 144 + dy - 5, w * 2, 1, Color.new(0, 0, 0, 110))
    end
    unless cname.to_s.empty?
      src = Cache.character(cname)
      sign = cname[/^[\!\$]./]
      if sign && sign.include?("$")
        cw = src.width / 3
        ch = src.height / 4
        sx = cw
        sy = 0
      else
        cw = src.width / 12
        ch = src.height / 8
        sx = ((cidx % 4) * 3 + 1) * cw
        sy = ((cidx / 4) * 4) * ch
      end
      scale = ch <= 36 ? 3 : 2
      dw = cw * scale
      dh = ch * scale
      dx = (160 - dw) / 2
      dy = 148 - dh
      bmp.stretch_blt(Rect.new(dx, dy, dw, dh), src, Rect.new(sx, sy, cw, ch))
    end
    bmp
  rescue Exception
    Bitmap.new(96, 96)
  end

  alias coop_pvp_dispose dispose
  def dispose
    @coop_pvp_bmp.dispose if @coop_pvp_bmp && !@coop_pvp_bmp.disposed?
    @coop_pvp_bmp = nil
    coop_pvp_dispose
  end
end

module Coop
  module PvP
    @peer_enabled = false
    @invite_pending = nil
    @saved_hp = nil
    @saved_mp = nil

    def self.enabled?; Coop::Config.bool?("pvp_enabled"); end
    def self.peer_enabled?; @peer_enabled; end
    def self.invite_pending; @invite_pending; end

    def self.reset
      @peer_enabled = false
      @invite_pending = nil
      @saved_hp = nil
      @saved_mp = nil
    end

    def self.toggle_enabled
      val = enabled? ? "0" : "1"
      Coop::Config.set("pvp_enabled", val)
      Coop::Net.send_msg("PVP_TOGGLE", { "on" => (val == "1"), "nick" => Coop::Config.nick }) if Coop::Net.connected?
      Coop::HUD.toast("Режим PvP: #{val == '1' ? 'ВКЛЮЧЁН' : 'ВЫКЛЮЧЕН'}")
    end

    def self.sync_toggle
      return unless Coop::Net.connected?
      Coop::Net.send_msg("PVP_TOGGLE", { "on" => enabled?, "nick" => Coop::Config.nick })
    end

    def self.save_pre_duel_stats
      actor = Coop::State.local_hero_actor
      return unless actor
      @saved_hp = [actor.hp, 1].max
      @saved_mp = actor.mp
    end

    def self.restore_after_duel
      actor = Coop::State.local_hero_actor
      return unless actor
      if @saved_hp
        actor.clear_states
        actor.hp = [@saved_hp, actor.mhp].min
        actor.mp = [@saved_mp, actor.mmp].min
        @saved_hp = nil
        @saved_mp = nil
      elsif actor.dead?
        actor.clear_states
        actor.hp = 1
      end
      Coop::State.send_hero_sync
    end

    def self.challenge_duel
      return unless Coop::Net.connected? && Coop::State.in_world?
      if SceneManager.scene_is?(Scene_Battle)
        Coop::HUD.toast("Нельзя вызвать на дуэль во время боя")
        return
      end
      unless enabled?
        Coop::Config.set("pvp_enabled", "1")
        sync_toggle
      end
      Coop::State.send_hero_sync
      if Coop::Net.host? && @peer_enabled
        # Если у обоих PvP включён — проверяем не в бою ли друг и запускаем
        if Coop::State.remote_pos["in_battle"]
          Coop::HUD.toast("Напарник сейчас в другом бою")
          return
        end
        host_start_duel
      else
        Coop::Net.send_msg("PVP_INVITE", { "nick" => Coop::Config.nick })
        Coop::HUD.toast("Вызов на дуэль отправлен напарнику!")
      end
    end

    def self.accept_invite
      return unless @invite_pending && Coop::Net.connected?
      return if SceneManager.scene_is?(Scene_Battle) || $game_message.busy?
      @invite_pending = nil
      Coop::Config.set("pvp_enabled", "1")
      sync_toggle
      Coop::State.send_hero_sync
      if Coop::Net.host?
        host_start_duel
      else
        Coop::Net.send_msg("PVP_ACCEPT", {})
      end
    end

    def self.host_start_duel
      return unless Coop::Net.host? && Coop::Net.connected?
      @invite_pending = nil
      SceneManager.snapshot_for_background if SceneManager.background_bitmap.nil?
      save_pre_duel_stats
      Coop::Battle.cleanup_guest_actors
      if !Coop::State.remote_hero.empty?
        Coop::State.apply_remote_hero(Coop::State.remote_hero, Coop::REMOTE_ACTOR_HOST)
      end
      BattleManager.setup(1, true, true)
      pvp_enemy = Game_PvpEnemy.new(Coop::REMOTE_ACTOR_HOST)
      $game_troop.instance_variable_set(:@enemies, [pvp_enemy])
      $game_troop.make_unique_names
      Coop::Battle.instance_variable_set(:@mode, :pvp_host)
      Coop::Net.send_msg("PVP_START", {
        "bb1" => ($game_map ? $game_map.battleback1_name.to_s : ""),
        "bb2" => ($game_map ? $game_map.battleback2_name.to_s : ""),
        "snap" => Coop::Battle.snapshot_battlers,
        "hero" => Coop::State.build_hero_snapshot
      })
      SceneManager.call(Scene_Battle)
    end

    def self.client_start_duel(msg)
      return unless Coop::Net.client?
      @invite_pending = nil
      SceneManager.snapshot_for_background if SceneManager.background_bitmap.nil?
      save_pre_duel_stats
      Coop::Battle.cleanup_guest_actors
      if msg["hero"].is_a?(Hash) && !msg["hero"].empty?
        Coop::State.apply_remote_hero(msg["hero"], Coop::REMOTE_ACTOR_CLIENT)
      end
      bb1 = msg["bb1"].to_s
      bb2 = msg["bb2"].to_s
      $game_map.change_battleback(bb1, bb2) if $game_map && (!bb1.empty? || !bb2.empty?)
      Coop::Battle.instance_variable_set(:@entering_client_battle, true)
      BattleManager.setup(1, true, true)
      pvp_enemy = Game_PvpEnemy.new(Coop::REMOTE_ACTOR_CLIENT)
      $game_troop.instance_variable_set(:@enemies, [pvp_enemy])
      $game_troop.make_unique_names
      Coop::Battle.instance_variable_set(:@mode, :pvp_client)
      Coop::Battle.apply_battlers_snapshot(msg["snap"])
      SceneManager.call(Scene_Battle)
      Coop::Battle.instance_variable_set(:@entering_client_battle, false)
    end

    def self.register_handlers
      Coop::Net.on("PVP_TOGGLE") do |msg|
        @peer_enabled = (msg["on"] == true)
        Coop::HUD.toast("#{msg['nick']} #{@peer_enabled ? 'включил' : 'выключил'} PvP") if defined?(Coop::HUD)
      end

      Coop::Net.on("PVP_INVITE") do |msg|
        if enabled? && !SceneManager.scene_is?(Scene_Battle) && !$game_message.busy?
          # Если PvP уже включён у обоих — принимаем автоматически
          accept_invite
        else
          @invite_pending = msg["nick"].to_s
          Coop::HUD.toast("#{msg['nick']} вызывает на дуэль (PvP)! [F5] — принять") if defined?(Coop::HUD)
        end
      end

      Coop::Net.on("PVP_ACCEPT") do |_msg|
        next unless Coop::Net.host?
        if SceneManager.scene_is?(Scene_Map) && !$game_message.busy?
          host_start_duel
        end
      end

      Coop::Net.on("PVP_START") do |msg|
        next unless Coop::Net.client?
        client_start_duel(msg)
      end
    end
  end
end

Coop::PvP.register_handlers

class Scene_Battle < Scene_Base
  alias coop_pvp_turn_start turn_start
  def turn_start
    if Coop::Battle.pvp_host? && !@pvp_turn_handled &&
       BattleManager.action_battler.is_a?(Game_PvpEnemy)
      pvp_enemy = BattleManager.action_battler
      pkt = Coop::Battle.wait_for_remote_turn(self)
      if pkt == :ended
        return
      elsif pkt.nil? || pkt["kind"].to_s == "escape"
        BattleManager.process_abort
        return
      end
      act = Game_Action.new(pvp_enemy)
      kind = pkt["kind"].to_s
      if kind == "item"
        act.set_item(pkt["id"].to_i)
      elsif kind == "skill"
        act.set_skill(pkt["id"].to_i)
      else
        act.set_guard
      end
      act.target_index = 0
      pvp_enemy.instance_variable_set(:@actions, [act])
      @pvp_turn_handled = true
      Coop::Battle.instance_variable_set(:@remote_item_override, (kind == "item")) if defined?(Coop::Battle)
      begin
        coop_pvp_turn_start
      ensure
        Coop::Battle.instance_variable_set(:@remote_item_override, false) if defined?(Coop::Battle)
      end
      return
    end
    coop_pvp_turn_start
  end

  alias coop_pvp_process_action_end process_action_end
  def process_action_end
    @pvp_turn_handled = false
    coop_pvp_process_action_end
  end
end
