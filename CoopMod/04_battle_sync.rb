# encoding: utf-8
#==============================================================================
# ■ CoopMod/04_battle_sync.rb — Совместная ATB-боёвка (как союзники в Black Souls)
#==============================================================================

module Coop
  module Battle
    @mode = :none # :none, :host, :client
    @waiting_remote_turn = false
    @remote_input = nil
    @client_my_turn = false
    @client_act_queue = []
    @client_pending_end = nil
    @skip_consume_item = false
    @remote_item_override = false
    @pre_battle_actors = nil
    @host_req_state = nil # nil, :waiting, :accepted, :busy
    @host_req_battle = nil
    AUTO_JOIN_RANGE = 4
    MOB_COOLDOWN_SEC = 15.0

    @ap_sync_tick = 0
    @invite_pending = nil
    @defeat_grace_until = Time.at(0)
    @pending_takeover_snap = nil
    @event_cooldowns = {}
    @active_battle_event = nil
    @finishing_battle = false
    @client_left_battle = false

    def self.finishing_battle?; @finishing_battle; end
    def self.finishing_battle=(v); @finishing_battle = !!v; end

    def self.mode; @mode; end
    def self.host_coop?; @mode == :host || @mode == :pvp_host; end
    def self.client_coop?; @mode == :client || @mode == :pvp_client; end
    def self.pvp?; @mode == :pvp_host || @mode == :pvp_client; end
    def self.pvp_host?; @mode == :pvp_host; end
    def self.pvp_client?; @mode == :pvp_client; end
    def self.active?; @mode != :none; end
    def self.waiting_remote_turn?; @waiting_remote_turn; end
    def self.client_my_turn?; @client_my_turn; end
    def self.skip_consume_item?; @skip_consume_item; end
    def self.remote_item_override?; @remote_item_override; end
    def self.remote_has_item_flag; @remote_has_item_flag; end
    def self.remote_has_item_flag=(v); @remote_has_item_flag = !!v; end
    def self.remote_battler?(b)
      return false unless b
      (b.respond_to?(:actor?) && b.actor? && b.id == Coop::REMOTE_ACTOR_HOST) || b.is_a?(Game_PvpEnemy)
    end
    def self.invite_pending; @invite_pending; end
    def self.clear_invite_pending; @invite_pending = nil; end
    def self.defeat_grace?; Time.now < @defeat_grace_until; end
    def self.set_defeat_grace(sec = 3.0)
      t = Time.now + sec
      @defeat_grace_until = t if t > @defeat_grace_until
    end

    def self.set_active_battle_event(mid, eid)
      m = mid.to_i; e = eid.to_i
      @active_battle_event = (m > 0 && e > 0) ? [m, e] : nil
    end

    def self.active_battle_event
      @active_battle_event
    end

    def self.mark_event_cooldown(mid, eid, sec = MOB_COOLDOWN_SEC)
      m = mid.to_i; e = eid.to_i
      return if m <= 0 || e <= 0
      @event_cooldowns[[m, e]] = Time.now + sec
    end

    def self.event_on_cooldown?(mid, eid)
      key = [mid.to_i, eid.to_i]
      dl = @event_cooldowns[key]
      return false unless dl
      if Time.now < dl
        true
      else
        @event_cooldowns.delete(key)
        false
      end
    end

    def self.partner_nearby_for_auto_join?
      return false unless Coop::Net.connected? && $game_map && $game_player
      rp = Coop::State.remote_pos
      return false unless rp["map_id"].to_i == $game_map.map_id && rp["map_id"].to_i > 0
      dist = ($game_player.x - rp["x"].to_i).abs + ($game_player.y - rp["y"].to_i).abs
      dist <= AUTO_JOIN_RANGE
    end

    def self.schedule_defeat_respawn
      set_defeat_grace(5.0)
      if $game_party
        $game_party.battle_members.each { |m| m.recover_all }
      end
      if $game_variables
        bf = Coop::State.shared_bonfire
        cur_m = $game_variables[31].to_i
        if bf && bf["map"].to_i > 0 && (cur_m <= 0 || (cur_m == 101 && bf["map"].to_i != 101))
          Coop::State.apply_bonfire_vars(bf["map"], bf["x"], bf["y"])
        elsif cur_m <= 0
          $game_variables[31] = 1
          $game_variables[29] = 20
          $game_variables[30] = 60
        end
        if $game_switches && $game_variables[31].to_i > 0 && $game_variables[31].to_i != 101
          Coop::State.without_broadcast do
            $game_switches[28] = true
            $game_switches[127] = true
            $game_switches[128] = true
          end
        end
        if $game_variables[14].to_i > 0 && $game_variables[862].to_i <= 0
          $game_variables[862] = $game_variables[14].to_i
        end
      end
      $game_map.interpreter.clear if $game_map && $game_map.respond_to?(:interpreter) && $game_map.interpreter
      ce_id = if $game_switches && $game_switches[675]
        ($game_variables && $game_variables[879].to_i > 0) ? 296 : 269
      elsif Coop::State.reverse_route_map?($game_map ? $game_map.map_id : 0)
        186
      else
        11
      end
      $game_temp.reserve_common_event(ce_id) if $game_temp
    end

    def self.reset_battle_state
      @mode = :none
      @waiting_remote_turn = false
      @remote_input = nil
      @client_my_turn = false
      @client_act_queue = []
      @client_pending_end = nil
      @skip_consume_item = false
      @remote_item_override = false
      @pre_battle_actors = nil
      @ap_sync_tick = 0
      @finishing_battle = false
      @client_left_battle = false
    end

    def self.on_peer_disconnected
      @waiting_remote_turn = false
      @remote_input = nil
      @invite_pending = nil
      if @mode == :host
        @pending_remove_guest = true
      elsif @mode == :pvp_host
        @pending_abort_pvp = true
      elsif @mode == :client || @mode == :pvp_client
        @client_my_turn = false
        @client_pending_end = { "res" => 1, "exp" => 0, "gold" => 0, "drops" => [], "pvp" => pvp? }
      end
    end

    # Индекс в пати симметричен: 0 (локальный герой) <-> 1 (напарник)
    def self.swap_party_idx(idx)
      return 1 if idx == 0
      return 0 if idx == 1
      idx
    end

    def self.guest_slot_id
      Coop::Net.host? ? Coop::REMOTE_ACTOR_HOST : Coop::REMOTE_ACTOR_CLIENT
    end

    def self.guest_actor
      $game_actors ? $game_actors[guest_slot_id] : nil
    end

    def self.insert_guest_actor
      return unless $game_party && $game_actors
      sid = guest_slot_id
      # Обновляем данные гостя из последнего снапшота
      if !Coop::State.remote_hero.empty?
        Coop::State.apply_remote_hero(Coop::State.remote_hero, sid)
      end
      actors_arr = $game_party.instance_variable_get(:@actors)
      return unless actors_arr
      actors_arr.delete(sid)
      # Вставляем на позицию 1 (сразу за основным героем, чтобы точно попасть в battle_members)
      if actors_arr.empty?
        actors_arr.push(sid)
      else
        actors_arr.insert(1, sid)
      end
      $game_party.refresh_coop_slots if $game_party.respond_to?(:refresh_coop_slots)
      $game_actors[sid].on_battle_start if $game_party.in_battle
      $game_player.refresh if $game_player
    end

    def self.cleanup_guest_actors
      return unless $game_party
      actors_arr = $game_party.instance_variable_get(:@actors)
      return unless actors_arr
      changed = false
      if @pre_battle_actors.is_a?(Array)
        actors_arr.replace(@pre_battle_actors.clone)
        @pre_battle_actors = nil
        changed = true
      end
      [Coop::REMOTE_ACTOR_HOST, Coop::REMOTE_ACTOR_CLIENT].each do |sid|
        changed = true if actors_arr.delete(sid)
      end
      $game_player.refresh if changed && $game_player
    end

    def self.battler_to_ref(b)
      return nil unless b
      if b.actor?
        idx = $game_party.members.index(b)
        idx ? ["p", idx] : nil
      else
        idx = $game_troop.members.index(b)
        idx ? ["e", idx] : nil
      end
    end

    def self.ref_to_battler(ref, swap_party = true)
      return nil unless ref.is_a?(Array) && ref.size == 2
      kind, idx = ref[0], ref[1].to_i
      if pvp? && swap_party
        return $game_troop.members[0] if kind == "p" && idx == 0
        return $game_party.members[0] if kind == "e" && idx == 0
      end
      if kind == "p"
        pidx = swap_party ? swap_party_idx(idx) : idx
        $game_party.members[pidx]
      elsif kind == "e"
        $game_troop.members[idx]
      else
        nil
      end
    end

    def self.snapshot_battlers
      party = $game_party.members.collect do |a|
        {
          "aid" => a.id,
          "lv" => a.level,
          "hp" => a.hp,
          "mp" => a.mp,
          "tp" => a.tp,
          "ap" => a.ap.to_i,
          "st" => a.states.collect { |s| s.id },
          "ch" => a.chanting? ? 1 : 0,
          "cc" => a.instance_variable_get(:@chant_count).to_i,
          "mc" => a.instance_variable_get(:@max_chant_count).to_i
        }
      end
      troop = $game_troop.members.collect do |e|
        {
          "eid" => e.enemy_id,
          "hp" => e.hp,
          "mp" => e.mp,
          "tp" => e.tp,
          "ap" => e.ap.to_i,
          "st" => e.states.collect { |s| s.id },
          "hid" => e.hidden? ? 1 : 0,
          "ch" => e.chanting? ? 1 : 0,
          "cc" => e.instance_variable_get(:@chant_count).to_i,
          "mc" => e.instance_variable_get(:@max_chant_count).to_i
        }
      end
      cds = {}
      qc = []
      g = pvp_host? ? $game_troop.members[0] : guest_actor
      if g
        if $game_temp && $game_temp.respond_to?(:cool_time)
          ct = $game_temp.cool_time[g]
          ct.each { |k, v| cds[k.to_s] = v.to_i if v.to_i > 0 } if ct.is_a?(Hash)
        end
        raw_qc = g.instance_variable_get(:@hzm_vxa_quickSkill_can_use_skill)
        qc = raw_qc.collect { |id| id.to_i } if raw_qc.is_a?(Array)
      end
      { "p" => party, "e" => troop, "cds" => cds, "qc" => qc }
    end

    def self.apply_battlers_snapshot(snap)
      return unless snap.is_a?(Hash)
      p_arr = snap["p"] || []
      e_arr = snap["e"] || []
      if pvp?
        if (d = p_arr[0]) && (e = $game_troop.members[0])
          e.hp = [[d["hp"].to_i, 0].max, e.mhp].min
          e.mp = [[d["mp"].to_i, 0].max, e.mmp].min
          e.tp = [[d["tp"].to_i, 0].max, e.max_tp].min
          e.ap = d["ap"].to_i
          e.coop_sync_states(d["st"] || [])
          e.coop_sync_chant(d["ch"].to_i == 1, d["cc"].to_i, d["mc"].to_i)
        end
        if (d = e_arr[0]) && (a = $game_party.members[0])
          a.hp = [[d["hp"].to_i, 0].max, a.mhp].min
          a.mp = [[d["mp"].to_i, 0].max, a.mmp].min
          a.tp = [[d["tp"].to_i, 0].max, a.max_tp].min
          a.ap = d["ap"].to_i
          a.coop_sync_states(d["st"] || [])
          a.coop_sync_chant(d["ch"].to_i == 1, d["cc"].to_i, d["mc"].to_i)
        end
        sync_client_skill_timers($game_party ? $game_party.members[0] : nil, snap)
        return
      end
      ui_dirty = false
      if $game_party && $game_actors
        actors_arr = $game_party.instance_variable_get(:@actors)
        if actors_arr && !actors_arr.empty?
          @pre_battle_actors ||= actors_arr.reject { |id| id == Coop::REMOTE_ACTOR_HOST || id == Coop::REMOTE_ACTOR_CLIENT }
          hero_id = @pre_battle_actors[0] || actors_arr[0]
          want = [hero_id, Coop::REMOTE_ACTOR_CLIENT]
          if p_arr.size > 2
            p_arr[2..-1].each do |ad|
              aid = ad["aid"].to_i
              next if aid <= 0 || aid == hero_id || aid == Coop::REMOTE_ACTOR_CLIENT || !$data_actors[aid]
              ally = $game_actors[aid]
              lv = [ad["lv"].to_i, 1].max
              ally.change_level(lv, false) if ally && ad.key?("lv") && ally.level != lv
              want.push(aid) unless want.include?(aid)
            end
          end
          if actors_arr != want
            old_ids = actors_arr.clone
            actors_arr.replace(want)
            want.each do |aid|
              $game_actors[aid].on_battle_start if !old_ids.include?(aid) && $game_party.in_battle && $game_actors[aid]
            end
            $game_party.refresh_coop_slots if $game_party.respond_to?(:refresh_coop_slots)
            ui_dirty = true
          end
        end
      end
      p_arr.each_with_index do |d, host_idx|
        cidx = swap_party_idx(host_idx)
        a = $game_party.members[cidx]
        next unless a
        a.hp = [[d["hp"].to_i, 0].max, a.mhp].min
        a.mp = [[d["mp"].to_i, 0].max, a.mmp].min
        a.tp = [[d["tp"].to_i, 0].max, a.max_tp].min
        a.ap = d["ap"].to_i
        a.coop_sync_states(d["st"] || [])
        a.coop_sync_chant(d["ch"].to_i == 1, d["cc"].to_i, d["mc"].to_i)
      end
      sync_client_skill_timers($game_party ? $game_party.members[0] : nil, snap)
      e_arr = snap["e"] || [] unless pvp?
      e_arr.each_with_index do |d, idx|
        e = $game_troop.members[idx]
        next unless e
        eid = d["eid"].to_i
        if eid > 0 && e.enemy_id != eid && $data_enemies && $data_enemies[eid]
          e.transform(eid)
          ui_dirty = true
        end
        new_hp = [[d["hp"].to_i, 0].max, e.mhp].min
        new_st = (d["st"] || []).collect { |id| id.to_i }
        was_hid = e.hidden? ? 1 : 0
        new_hid = d["hid"].to_i
        ui_dirty = true if e.hp != new_hp || was_hid != new_hid || e.states.collect(&:id) != new_st
        e.hp = new_hp
        e.mp = [[d["mp"].to_i, 0].max, e.mmp].min
        e.tp = [[d["tp"].to_i, 0].max, e.max_tp].min
        e.ap = d["ap"].to_i
        new_hid == 1 ? e.hide : e.appear
        e.coop_sync_states(new_st)
        e.coop_sync_chant(d["ch"].to_i == 1, d["cc"].to_i, d["mc"].to_i)
      end
      if ui_dirty && SceneManager.scene_is?(Scene_Battle)
        sc = SceneManager.scene
        ss = sc.instance_variable_get(:@spriteset)
        es = ss ? ss.instance_variable_get(:@saba_enemyStatusSprite) : nil
        es.instance_variable_set(:@enemy_hps, nil) if es
        if sc.respond_to?(:refresh_status) && sc.instance_variable_get(:@status_window)
          sc.refresh_status
        end
      end
    end

    def self.sync_client_skill_timers(hero, snap)
      return unless hero && snap.is_a?(Hash)
      if snap["cds"].is_a?(Hash) && $game_temp && $game_temp.respond_to?(:cool_time)
        ct = ($game_temp.cool_time[hero] ||= {})
        ct.clear
        snap["cds"].each { |k, v| ct[k.to_i] = v.to_i if v.to_i > 0 }
      end
      if snap["qc"].is_a?(Array)
        hero.instance_variable_set(:@hzm_vxa_quickSkill_can_use_skill, snap["qc"].collect { |id| id.to_i })
        if snap["qc"].empty? && $game_party && $game_party.respond_to?(:hzm_vxa_quickSkill_can_use_item)
          arr = $game_party.hzm_vxa_quickSkill_can_use_item
          arr.clear if arr.is_a?(Array)
        end
      end
    end

    def self.build_bat_start_payload(troop_id, can_escape, can_lose, mid_join = false)
      ev = @active_battle_event
      {
        "tid" => troop_id,
        "esc" => !!can_escape,
        "lose" => !!can_lose,
        "bb1" => ($game_map ? $game_map.battleback1_name.to_s : ""),
        "bb2" => ($game_map ? $game_map.battleback2_name.to_s : ""),
        "mid" => !!mid_join,
        "emap" => (ev ? ev[0] : 0),
        "eid" => (ev ? ev[1] : 0),
        "snap" => snapshot_battlers,
        "hero" => Coop::State.build_hero_snapshot
      }
    end

    def self.send_ap_tick
      return unless host_coop? && Coop::Net.connected?
      @ap_sync_tick += 1
      return if @ap_sync_tick < 4
      @ap_sync_tick = 0
      p_ap = $game_party.members.collect { |a| [a.ap.to_i, a.chanting? ? 1 : 0, a.instance_variable_get(:@chant_count).to_i, a.instance_variable_get(:@max_chant_count).to_i] }
      e_ap = $game_troop.members.collect { |e| [e.ap.to_i, e.chanting? ? 1 : 0, e.instance_variable_get(:@chant_count).to_i, e.instance_variable_get(:@max_chant_count).to_i] }
      Coop::Net.send_msg("BAT_AP", { "p" => p_ap, "e" => e_ap })
    end

    # Хост ожидает ход Клиента (для Актора 191 или PvP-соперника)
    def self.wait_for_remote_turn(scene)
      @waiting_remote_turn = true
      @remote_input = nil
      @client_left_battle = false
      turn_wait_start = Time.now
      Coop::Net.send_msg("BAT_TURN_REQ", {
        "esc" => BattleManager.can_escape?,
        "snap" => snapshot_battlers
      })
      while @waiting_remote_turn && Coop::Net.connected? && host_coop? && !scene.scene_changing?
        scene.update_for_wait
        if @client_left_battle || (Time.now - turn_wait_start > 2.5 && Coop::State.remote_pos["in_battle"] != true)
          @client_left_battle = false
          @pending_remove_guest = true
          Coop::HUD.toast("Напарник уже не в бою — продолжаем бой!") if defined?(Coop::HUD)
        end
        if @pending_abort_pvp
          @pending_abort_pvp = false
          @waiting_remote_turn = false
          return { "kind" => "escape" }
        end
        if @pending_remove_guest
          @pending_remove_guest = false
          cleanup_guest_actors
          scene.refresh_status
          @waiting_remote_turn = false
          return nil
        end
        if @remote_input
          pkt = @remote_input
          @remote_input = nil
          if pkt["quick"]
            execute_remote_quick_action(scene, pkt)
            if scene.scene_changing? || BattleManager.judge_win_loss
              @waiting_remote_turn = false
              return :ended
            end
            turn_wait_start = Time.now
            Coop::Net.send_msg("BAT_TURN_REQ", {
              "esc" => BattleManager.can_escape?,
              "snap" => snapshot_battlers
            })
            next
          end
          @waiting_remote_turn = false
          return pkt
        end
      end
      @waiting_remote_turn = false
      nil
    end

    def self.execute_remote_quick_action(scene, pkt)
      actor = pvp_host? ? $game_troop.members[0] : guest_actor
      return unless actor
      kind = pkt["kind"].to_s
      oid = pkt["id"].to_i
      tidx = pkt["tgt"].to_i
      act = Game_Action.new(actor)
      if kind == "skill"
        act.set_skill(oid)
      elsif kind == "item"
        act.set_item(oid)
      else
        return
      end
      act.target_index = adjust_client_target_idx(act, tidx)
      actor.actions.unshift(act)
      @skip_consume_item = (kind == "item")
      @remote_item_override = (kind == "item")
      begin
        scene.coop_run_subject_action(actor)
      ensure
        @skip_consume_item = false
        @remote_item_override = false
      end
      actor.actions.shift if actor.actions.first == act
      scene.refresh_status
    end

    def self.adjust_client_target_idx(action, tidx)
      return tidx unless action && action.item
      return 0 if pvp_host?
      if action.item.for_friend?
        return swap_party_idx(tidx)
      end
      tidx
    end

    # Запись и отправка действия в бою (вызывается у Хоста)
    def self.begin_record_action(subject, item)
      return unless host_coop?
      @targets_recorded = false
      @rec_action = {
        "subj" => battler_to_ref(subject),
        "kind" => (item.is_a?(RPG::Item) ? "item" : "skill"),
        "id" => (item ? item.id : 1),
        "anim" => (item ? item.animation_id : -1),
        "tgts" => [],
        "hits" => []
      }
    end

    def self.record_targets(targets)
      return unless host_coop? && @rec_action && !@targets_recorded
      @targets_recorded = true
      @rec_action["tgts"] = targets.collect { |t| battler_to_ref(t) }.compact
    end

    def self.record_hit(subject, target, item, tag = "normal")
      return unless host_coop? && @rec_action
      r = target.result
      @rec_action["hits"].push({
        "tag" => tag,
        "s" => battler_to_ref(subject),
        "t" => battler_to_ref(target),
        "id" => (item ? item.id : 1),
        "k" => (item.is_a?(RPG::Item) ? "item" : "skill"),
        "hp_d" => r.hp_damage.to_i,
        "mp_d" => r.mp_damage.to_i,
        "tp_d" => r.tp_damage.to_i,
        "crit" => !!r.critical,
        "miss" => !!r.missed,
        "evd" => !!r.evaded,
        "add_st" => r.added_states.clone,
        "rem_st" => r.removed_states.clone
      })
    end

    def self.flush_record_action
      return unless host_coop? && @rec_action
      @rec_action["snap"] = snapshot_battlers
      Coop::Net.send_msg("BAT_ACT", @rec_action)
      @rec_action = nil
    end

    # Клиент просит Хоста запустить бой (только если Хост рядом на той же карте)
    def self.client_request_host_battle(troop_id, can_escape, can_lose, event_id = 0)
      return false unless Coop::Net.client? && Coop::Net.connected?
      return false unless Coop::Config.bool?("auto_join_battle") && partner_nearby_for_auto_join?
      Coop::State.send_hero_sync
      @host_req_state = :waiting
      @host_req_battle = nil
      Coop::Net.send_msg("BAT_HOST_REQ", {
        "tid" => troop_id,
        "esc" => !!can_escape,
        "lose" => !!can_lose,
        "map_id" => ($game_map ? $game_map.map_id : 0),
        "eid" => event_id.to_i,
        "bb1" => ($game_map ? $game_map.battleback1_name.to_s : ""),
        "bb2" => ($game_map ? $game_map.battleback2_name.to_s : "")
      })
      deadline = Time.now + 4.0
      while @host_req_state == :waiting && Coop::Net.connected? && Time.now < deadline
        Graphics.update
        Input.update
      end
      if @host_req_state == :accepted && @host_req_battle
        true
      else
        @host_req_state = nil
        false
      end
    end

    def self.join_invited_battle
      unless Coop::Net.connected?
        Coop::HUD.toast("Нет подключения к напарнику")
        return
      end
      if SceneManager.scene_is?(Scene_Battle)
        Coop::HUD.toast("Вы уже в бою")
        return
      end
      if $game_message.busy?
        Coop::HUD.toast("Завершите диалог перед входом в бой")
        return
      end
      if @invite_pending && @invite_pending["from_client"]
        @invite_pending = nil
        Coop::Net.send_msg("BAT_TAKEOVER_REQ", {})
        Coop::HUD.toast("Присоединяемся к бою напарника...")
        return
      end
      Coop::State.send_hero_sync
      Coop::Net.send_msg("BAT_JOIN_REQ", {})
      Coop::HUD.toast("Подключаемся к бою напарника...")
    end

    def self.handle_f5_hotkey
      return unless Coop::Net.connected? && Coop::State.in_world?
      unless SceneManager.scene_is?(Scene_Map)
        Coop::HUD.toast("Нажмите [F5] на карте, выйдя из меню")
        return
      end
      if @invite_pending
        join_invited_battle
      elsif Coop::State.remote_pos["in_battle"] == true
        if Coop::Net.client?
          if $game_message.busy?
            Coop::HUD.toast("Завершите диалог перед входом в бой")
            return
          end
          Coop::State.send_hero_sync
          Coop::Net.send_msg("BAT_JOIN_REQ", {})
          Coop::HUD.toast("Подключаемся к бою Хоста...")
        else
          if $game_message.busy?
            Coop::HUD.toast("Завершите диалог перед входом в бой")
            return
          end
          Coop::Net.send_msg("BAT_TAKEOVER_REQ", {})
          Coop::HUD.toast("Присоединяемся к бою напарника...")
        end
      elsif defined?(Coop::PvP) && Coop::PvP.invite_pending
        Coop::PvP.accept_invite
      elsif defined?(Coop::Trade) && Coop::Trade.invite_pending
        Coop::Trade.accept_invite
      elsif defined?(Coop::PvP) && Coop::PvP.enabled? && Coop::PvP.peer_enabled? &&
            $game_map && Coop::State.remote_pos["map_id"].to_i == $game_map.map_id
        dist = ($game_player.x - Coop::State.remote_pos["x"].to_i).abs + ($game_player.y - Coop::State.remote_pos["y"].to_i).abs
        if dist <= 2
          Coop::PvP.challenge_duel
        else
          Coop::HUD.toast("Подойдите ближе к другу (<=2 тайла) для дуэли [F5]")
        end
      else
        Coop::HUD.toast("Нет активного боя, дуэли или обмена для [F5]")
      end
    end

    def self.client_start_coop_battle(msg)
      @invite_pending = nil
      @mode = :client
      @client_my_turn = false
      @client_act_queue = []
      @client_pending_end = nil
      set_active_battle_event(msg["emap"], msg["eid"])
      if msg["hero"].is_a?(Hash) && !msg["hero"].empty?
        Coop::State.apply_remote_hero(msg["hero"], Coop::REMOTE_ACTOR_CLIENT)
      end
      tid = msg["tid"].to_i
      can_esc = (msg["esc"] == true)
      can_lose = (msg["lose"] == true)
      bb1 = msg["bb1"].to_s
      bb2 = msg["bb2"].to_s
      if $game_map && (!bb1.empty? || !bb2.empty?)
        $game_map.change_battleback(bb1, bb2)
      end
      @entering_client_battle = true
      @pre_battle_actors = ($game_party && $game_party.instance_variable_get(:@actors)) ? $game_party.instance_variable_get(:@actors).reject { |id| id == Coop::REMOTE_ACTOR_HOST || id == Coop::REMOTE_ACTOR_CLIENT } : nil
      BattleManager.setup(tid, can_esc, can_lose)
      insert_guest_actor
      apply_battlers_snapshot(msg["snap"])
      if SceneManager.scene_is?(Scene_Battle)
        SceneManager.goto(Scene_Battle)
      else
        SceneManager.call(Scene_Battle)
      end
      @entering_client_battle = false
    end

    def self.entering_client_battle?; !!@entering_client_battle; end

    def self.pop_client_act
      @client_act_queue.shift
    end

    def self.pop_client_end
      res = @client_pending_end
      @client_pending_end = nil
      res
    end

    def self.register_handlers
      Coop::Net.on("BAT_INVITE") do |msg|
        @invite_pending = msg
        Coop::HUD.toast("Друг в бою! Нажмите [F5] чтобы вступить") if defined?(Coop::HUD)
      end

      Coop::Net.on("BAT_START") do |msg|
        if Coop::Net.client?
          if @host_req_state == :waiting
            @host_req_state = :accepted
            @host_req_battle = msg
            # Непосредственный старт произойдёт в client_request_host_battle / следующем шаге
            @pending_client_start = msg
          else
            # Автоматический вход (если Хост рядом, takeover или это ответ на BAT_JOIN_REQ) или по приглашению
            is_takeover = @expecting_takeover == true
            @expecting_takeover = false
            near_host = $game_map && msg["emap"].to_i > 0 ? (msg["emap"].to_i == $game_map.map_id && partner_nearby_for_auto_join?) : partner_nearby_for_auto_join?
            if is_takeover || (msg["mid"] && !SceneManager.scene_is?(Scene_Battle))
              $game_message.clear if $game_message
              client_start_coop_battle(msg)
            elsif !$game_message.busy? && !SceneManager.scene_is?(Scene_Battle) &&
                  Coop::Config.bool?("auto_join_battle") && near_host
              client_start_coop_battle(msg)
            else
              @invite_pending = msg
              Coop::HUD.toast("Друг начал бой! [F5] — вступить в бой") if defined?(Coop::HUD)
            end
          end
        end
      end

      Coop::Net.on("BAT_BUSY") do |_msg|
        @host_req_state = :busy
      end

      Coop::Net.on("BAT_HOST_REQ") do |msg|
        next unless Coop::Net.host?
        if SceneManager.scene_is?(Scene_Battle) || $game_party.in_battle ||
           !SceneManager.scene_is?(Scene_Map) || $game_message.busy? ||
           !$game_map || msg["map_id"].to_i != $game_map.map_id || !partner_nearby_for_auto_join?
          Coop::Net.send_msg("BAT_BUSY", {})
          next
        end
        tid = msg["tid"].to_i
        if $data_troops[tid]
          bb1 = msg["bb1"].to_s
          bb2 = msg["bb2"].to_s
          $game_map.change_battleback(bb1, bb2) if $game_map && (!bb1.empty? || !bb2.empty?)
          set_active_battle_event(msg["map_id"], msg["eid"])
          @force_include_guest = true
          BattleManager.setup(tid, msg["esc"] == true, msg["lose"] == true)
          SceneManager.call(Scene_Battle)
        else
          Coop::Net.send_msg("BAT_BUSY", {})
        end
      end

      Coop::Net.on("BAT_MOB_CD") do |msg|
        mark_event_cooldown(msg["m"] || msg["map_id"], msg["e"] || msg["eid"], MOB_COOLDOWN_SEC)
      end

      Coop::Net.on("BAT_SOLO_END") do |_msg|
        next unless Coop::Net.host?
        @invite_pending = nil if @invite_pending && @invite_pending["from_client"]
      end

      Coop::Net.on("BAT_CLIENT_LEFT") do |_msg|
        next unless Coop::Net.host?
        @client_left_battle = true
      end

      Coop::Net.on("BAT_JOIN_REQ") do |_msg|
        next unless Coop::Net.host?
        unless SceneManager.scene_is?(Scene_Battle)
          Coop::Net.send_msg("BAT_ENDED_ERR", {})
          next
        end
        insert_guest_actor
        SceneManager.scene.refresh_status if SceneManager.scene.respond_to?(:refresh_status)
        payload = build_bat_start_payload($game_troop.instance_variable_get(:@troop_id) || 1, BattleManager.can_escape?, BattleManager.instance_variable_get(:@can_lose) == true, true)
        Coop::Net.send_msg("BAT_START", payload)
        Coop::HUD.toast("Напарник присоединился к бою!") if defined?(Coop::HUD)
      end

      Coop::Net.on("BAT_ENDED_ERR") do |_msg|
        @invite_pending = nil
        Coop::HUD.toast("Бой напарника уже завершился") if defined?(Coop::HUD)
      end

      Coop::Net.on("BAT_CLIENT_SOLO") do |msg|
        next unless Coop::Net.host?
        @invite_pending = msg.merge("from_client" => true)
        Coop::HUD.toast("#{msg['nick']} вступил в бой! [F5] — присоединиться") if defined?(Coop::HUD)
      end

      Coop::Net.on("BAT_TAKEOVER_REQ") do |_msg|
        next unless Coop::Net.client?
        alive_e = ($game_troop && !$game_troop.alive_members.empty?)
        alive_p = ($game_party && !$game_party.alive_members.empty?)
        changing = SceneManager.scene && SceneManager.scene.scene_changing?
        if SceneManager.scene_is?(Scene_Battle) && !active? && !changing &&
           !@finishing_battle && alive_e && alive_p
          tid = $game_troop.instance_variable_get(:@troop_id) || 1
          ev = active_battle_event
          Coop::Net.send_msg("BAT_TAKEOVER_START", {
            "tid" => tid,
            "esc" => BattleManager.can_escape?,
            "lose" => BattleManager.instance_variable_get(:@can_lose) == true,
            "bb1" => ($game_map ? $game_map.battleback1_name.to_s : ""),
            "bb2" => ($game_map ? $game_map.battleback2_name.to_s : ""),
            "emap" => ev ? ev[0] : 0,
            "eid" => ev ? ev[1] : 0,
            "snap" => snapshot_battlers
          })
          @expecting_takeover = true
          $game_message.clear if $game_message
          ev_proc = BattleManager.instance_variable_get(:@event_proc)
          ev_proc.call(-1) if ev_proc
          BattleManager.event_proc = nil
          BattleManager.replay_bgm_and_bgs
          SceneManager.return
          BattleManager.battle_end(1)
        else
          Coop::Net.send_msg("BAT_ENDED_ERR", {})
        end
      end

      Coop::Net.on("BAT_TAKEOVER_START") do |msg|
        next unless Coop::Net.host?
        if SceneManager.scene_is?(Scene_Battle) || $game_party.in_battle ||
           !SceneManager.scene_is?(Scene_Map) || $game_message.busy?
          next
        end
        e_list = (msg["snap"] && msg["snap"]["e"]) ? msg["snap"]["e"] : []
        if e_list.empty? || e_list.all? { |d| d["hp"].to_i <= 0 }
          @invite_pending = nil
          Coop::HUD.toast("Бой напарника уже завершился") if defined?(Coop::HUD)
          next
        end
        tid = msg["tid"].to_i
        if $data_troops[tid]
          bb1 = msg["bb1"].to_s
          bb2 = msg["bb2"].to_s
          $game_map.change_battleback(bb1, bb2) if $game_map && (!bb1.empty? || !bb2.empty?)
          set_active_battle_event(msg["emap"].to_i, msg["eid"].to_i) if msg["eid"].to_i > 0
          @pending_takeover_snap = msg["snap"]
          @is_takeover_battle = true
          @force_include_guest = true
          BattleManager.setup(tid, msg["esc"] == true, msg["lose"] == true)
          SceneManager.call(Scene_Battle)
        end
      end

      Coop::Net.on("BAT_AP") do |msg|
        next unless client_coop? && SceneManager.scene_is?(Scene_Battle)
        if pvp?
          if (arr = (msg["p"] || [])[0]) && (e = $game_troop.members[0])
            e.ap = arr[0].to_i
            e.coop_sync_chant(arr[1].to_i == 1, arr[2].to_i, arr[3].to_i)
          end
          if (arr = (msg["e"] || [])[0]) && (a = $game_party.members[0])
            a.ap = arr[0].to_i
            a.coop_sync_chant(arr[1].to_i == 1, arr[2].to_i, arr[3].to_i)
          end
          SceneManager.scene.refresh_ap if SceneManager.scene.respond_to?(:refresh_ap)
          next
        end
        (msg["p"] || []).each_with_index do |arr, hidx|
          a = $game_party.members[swap_party_idx(hidx)]
          next unless a
          a.ap = arr[0].to_i
          a.coop_sync_chant(arr[1].to_i == 1, arr[2].to_i, arr[3].to_i)
        end
        (msg["e"] || []).each_with_index do |arr, idx|
          e = $game_troop.members[idx]
          next unless e
          e.ap = arr[0].to_i
          e.coop_sync_chant(arr[1].to_i == 1, arr[2].to_i, arr[3].to_i)
        end
        SceneManager.scene.refresh_ap if SceneManager.scene.respond_to?(:refresh_ap)
      end

      Coop::Net.on("BAT_TURN_REQ") do |msg|
        unless client_coop? && SceneManager.scene_is?(Scene_Battle)
          Coop::Net.send_msg("BAT_CLIENT_LEFT", {}) if Coop::Net.client? && Coop::Net.connected?
          next
        end
        apply_battlers_snapshot(msg["snap"]) if msg["snap"]
        @client_my_turn = true
      end

      Coop::Net.on("BAT_INPUT") do |msg|
        next unless host_coop?
        @remote_input = msg
      end

      Coop::Net.on("BAT_ACT") do |msg|
        unless client_coop?
          Coop::Net.send_msg("BAT_CLIENT_LEFT", {}) if Coop::Net.client? && Coop::Net.connected? && !SceneManager.scene_is?(Scene_Battle)
          next
        end
        @client_act_queue.push(msg)
      end

      Coop::Net.on("BAT_SNAP") do |msg|
        next unless client_coop? && SceneManager.scene_is?(Scene_Battle)
        apply_battlers_snapshot(msg["snap"])
        SceneManager.scene.refresh_status
      end

      Coop::Net.on("BAT_END") do |msg|
        next unless client_coop?
        @client_my_turn = false
        @client_pending_end = msg
      end
    end

    def self.consume_pending_client_start
      if @pending_client_start
        msg = @pending_client_start
        @pending_client_start = nil
        client_start_coop_battle(msg)
        return true
      end
      false
    end

    def self.force_include_guest?; @force_include_guest; end
    def self.force_include_guest=(v); @force_include_guest = v; end
  end
end

Coop::Battle.register_handlers

#==============================================================================
# ■ Вспомогательные методы для синхронизации состояний и чтений
#==============================================================================
class Game_Battler < Game_BattlerBase
  def coop_sync_states(state_ids)
    @states = state_ids.collect { |id| id.to_i }
    @state_turns ||= {}
    @states.each { |id| @state_turns[id] ||= 1 }
    refresh
  end

  def coop_sync_chant(is_ch, cc, mc)
    if is_ch
      @chant_count = cc
      @max_chant_count = mc
    else
      @chant_object = nil if respond_to?(:clear_chant) && @chant_count != 0
      @chant_count = 0
    end
  end
end

class Game_Battler < Game_BattlerBase
  alias coop_gb_item_conditions_met? item_conditions_met?
  def item_conditions_met?(item)
    if Coop::Battle.host_coop? && (Coop::Battle.remote_battler?(self) || Coop::Battle.remote_item_override?)
      prev = Coop::Battle.remote_has_item_flag
      Coop::Battle.remote_has_item_flag = true
      begin
        return coop_gb_item_conditions_met?(item)
      ensure
        Coop::Battle.remote_has_item_flag = prev
      end
    end
    coop_gb_item_conditions_met?(item)
  end
end

class Game_Party < Game_Unit
  def refresh_coop_slots
    $game_player.refresh if $game_player
  end

  alias coop_party_max_battle_members max_battle_members
  def max_battle_members
    m = coop_party_max_battle_members
    (Coop::Battle.host_coop? || Coop::Battle.client_coop?) ? [m, 5].max : m
  end

  alias coop_party_has_item? has_item?
  def has_item?(item, include_equip = false)
    return true if item && Coop::Battle.remote_has_item_flag
    coop_party_has_item?(item, include_equip)
  end

  alias coop_consume_item consume_item
  def consume_item(item)
    return if Coop::Battle.skip_consume_item?
    coop_consume_item(item)
  end
end

class Game_System
  alias coop_on_before_save on_before_save
  def on_before_save
    Coop::Battle.cleanup_guest_actors
    coop_on_before_save
  end
end

#==============================================================================
# ■ Перехват старта боя у Клиента (делегирование Хосту для общего боя)
#==============================================================================
class Game_Interpreter
  alias coop_cmd_301 command_301
  def command_301
    return if Coop::Battle.defeat_grace?
    map_id = $game_map ? $game_map.map_id : 0
    if @event_id.to_i > 0 && Coop::Battle.event_on_cooldown?(map_id, @event_id.to_i)
      @branch[@indent] = 0 if @branch
      return
    end
    Coop::Battle.set_active_battle_event(map_id, @event_id.to_i)
    if Coop::Net.client? && Coop::Net.connected? && !Coop::Battle.entering_client_battle? && !$game_party.in_battle
      if @params[0] == 0
        troop_id = @params[1]
      elsif @params[0] == 1
        troop_id = $game_variables[@params[1]]
      else
        troop_id = $game_player.make_encounter_troop_id
      end
      if $data_troops[troop_id] && Coop::Config.bool?("auto_join_battle") && Coop::Battle.partner_nearby_for_auto_join?
        if Coop::Battle.client_request_host_battle(troop_id, @params[2], @params[3], @event_id.to_i)
          $game_player.make_encounter_count
          Coop::Battle.consume_pending_client_start
          @branch[@indent] = 1 if @branch
          BattleManager.event_proc = Proc.new { |n| @branch[@indent] = n if @branch }
          Fiber.yield
          return
        end
      end
    end
    coop_cmd_301
  end
end

class Scene_Map < Scene_Base
  alias coop_battle_update_encounter update_encounter
  def update_encounter
    if Coop::Battle.defeat_grace?
      $game_player.make_encounter_count if $game_player
      return
    end
    if Coop::Net.client? && Coop::Net.connected? && $game_player.encounter
      Coop::Battle.set_active_battle_event(0, 0)
      troop_id = $game_player.make_encounter_troop_id
      $game_player.instance_variable_set(:@encounter_count, nil)
      $game_player.make_encounter_count
      if $data_troops[troop_id] && Coop::Config.bool?("auto_join_battle") && Coop::Battle.partner_nearby_for_auto_join? &&
         Coop::Battle.client_request_host_battle(troop_id, true, false, 0)
        Coop::Battle.consume_pending_client_start
        return
      elsif $data_troops[troop_id]
        BattleManager.setup(troop_id, true, false)
        BattleManager.on_encounter
        SceneManager.call(Scene_Battle)
        return
      end
    end
    Coop::Battle.set_active_battle_event(0, 0)
    coop_battle_update_encounter
  end
end

#==============================================================================
# ■ Расширения BattleManager и Scene_Battle для синхронного ATB-боя
#==============================================================================
module BattleManager
  class << self
    alias coop_bm_process_victory process_victory
    alias coop_bm_process_abort   process_abort
    alias coop_bm_process_defeat  process_defeat
    alias coop_bm_battle_end      battle_end
    alias coop_bm_replay_bgm      replay_bgm_and_bgs
  end

  if respond_to?(:action_battler)
    class << self
      alias coop_bm_action_battler action_battler
    end
    def self.action_battler
      r = coop_bm_action_battler
      return r if r
      if Coop::Battle.client_coop?
        a = @actor_index ? actor : nil
        return a || ($game_party ? $game_party.members[0] : nil)
      end
      nil
    end
  end

  def self.replay_bgm_and_bgs
    @map_bgm.replay if @map_bgm && !$BTEST
    @map_bgs.replay if @map_bgs && !$BTEST
  end

  def self.process_victory
    Coop::Battle.finishing_battle = true
    if Coop::Battle.pvp_host?
      Coop::Net.send_msg("BAT_END", { "res" => 0, "pvp" => true })
      play_battle_end_me
      replay_bgm_and_bgs
      $game_message.add("Победа в дуэли!")
      wait_for_message
      Coop::PvP.restore_after_duel
      SceneManager.return
      battle_end(0)
      return true
    elsif Coop::Battle.host_coop?
      exp = $game_troop.exp_total
      gold = $game_troop.gold_total
      drops = $game_troop.make_drop_items.collect { |it|
        k = it.is_a?(RPG::Weapon) ? "w" : (it.is_a?(RPG::Armor) ? "a" : "i")
        [k, it.id]
      }
      ev = Coop::Battle.active_battle_event
      end_pkt = { "res" => 0, "exp" => exp, "gold" => gold, "drops" => drops }
      if ev && ev[1].to_i > 0
        end_pkt["emap"] = ev[0].to_i
        end_pkt["eid"] = ev[1].to_i
        Coop::Battle.mark_event_cooldown(ev[0], ev[1], Coop::Battle::MOB_COOLDOWN_SEC)
      end
      Coop::Net.send_msg("BAT_END", end_pkt)
      play_battle_end_me
      replay_bgm_and_bgs
      $game_message.add(sprintf(Vocab::Victory, $game_party.name))
      display_exp
      if gold > 0
        $game_message.add('\.' + sprintf(Vocab::ObtainGold, gold))
        $game_party.gain_gold(gold)
      end
      wait_for_message
      drops.each do |k, did|
        it = k == "w" ? $data_weapons[did] : (k == "a" ? $data_armors[did] : $data_items[did])
        if it
          $game_party.gain_item(it, 1)
          $game_message.add(sprintf(Vocab::ObtainItem, it.name))
        end
      end
      wait_for_message
      # Опыт выдаём только реальному герою и обычным союзникам (не гостю 191)
      $game_party.all_members.each do |actor|
        next if actor.id == Coop::REMOTE_ACTOR_HOST
        actor.gain_exp(exp)
      end
      wait_for_message
      SceneManager.return
      battle_end(0)
      return true
    end
    coop_bm_process_victory
  end

  def self.process_abort
    Coop::Battle.finishing_battle = true
    if Coop::Battle.pvp_host?
      Coop::Net.send_msg("BAT_END", { "res" => 1, "pvp" => true })
      replay_bgm_and_bgs
      Coop::PvP.restore_after_duel
      SceneManager.return
      battle_end(1)
      return true
    elsif Coop::Battle.host_coop?
      ev = Coop::Battle.active_battle_event
      end_pkt = { "res" => 1 }
      if ev && ev[1].to_i > 0
        end_pkt["emap"] = ev[0].to_i
        end_pkt["eid"] = ev[1].to_i
        Coop::Battle.mark_event_cooldown(ev[0], ev[1], Coop::Battle::MOB_COOLDOWN_SEC)
      end
      Coop::Net.send_msg("BAT_END", end_pkt)
      Coop::Battle.set_defeat_grace(3.0)
    end
    coop_bm_process_abort
  end

  def self.process_defeat
    Coop::Battle.finishing_battle = true
    if Coop::Battle.pvp_host?
      Coop::Net.send_msg("BAT_END", { "res" => 2, "pvp" => true, "lose" => true })
      replay_bgm_and_bgs
      $game_message.add("Вы проиграли дуэль...")
      wait_for_message
      Coop::PvP.restore_after_duel
      SceneManager.return
      battle_end(2)
      return true
    elsif Coop::Battle.host_coop?
      had_ev = !@event_proc.nil?
      can_l = (@can_lose == true)
      ev = Coop::Battle.active_battle_event
      end_pkt = { "res" => 2, "lose" => can_l }
      if ev && ev[1].to_i > 0
        end_pkt["emap"] = ev[0].to_i
        end_pkt["eid"] = ev[1].to_i
        Coop::Battle.mark_event_cooldown(ev[0], ev[1], Coop::Battle::MOB_COOLDOWN_SEC)
      end
      Coop::Net.send_msg("BAT_END", end_pkt)
      Coop::Battle.set_defeat_grace(5.0)
      coop_bm_process_defeat
      Coop::Battle.schedule_defeat_respawn if can_l && !had_ev
      return true
    end
    coop_bm_process_defeat
  end

  def self.battle_end(result)
    ev = Coop::Battle.active_battle_event
    if ev && ev[1].to_i > 0
      Coop::Battle.mark_event_cooldown(ev[0], ev[1], Coop::Battle::MOB_COOLDOWN_SEC)
      if Coop::Net.connected?
        Coop::Net.send_msg("BAT_MOB_CD", {
          "map_id" => ev[0].to_i,
          "eid" => ev[1].to_i,
          "sec" => Coop::Battle::MOB_COOLDOWN_SEC
        })
      end
    end
    was_client_coop = Coop::Battle.client_coop?
    was_pvp = Coop::Battle.pvp?
    if Coop::Net.client? && Coop::Net.connected? && !was_pvp
      Coop::Net.send_msg(was_client_coop ? "BAT_CLIENT_LEFT" : "BAT_SOLO_END", {})
    end
    Coop::Battle.set_defeat_grace(3.0) unless Coop::Battle.defeat_grace?
    Coop::Battle.cleanup_guest_actors
    Coop::Battle.reset_battle_state
    coop_bm_battle_end(result)
  end
end

class Scene_Battle < Scene_Base
  alias coop_sb_start start
  def start
    Coop::KeyInput.text_mode = false if defined?(Coop::KeyInput)
    if $game_temp && $game_temp.respond_to?(:battle_equip) && $game_temp.battle_equip
      coop_sb_start
      return
    end
    # Хост при старте обычного боя решает, кооп-бой ли это (PvP уже настроен заранее)
    if Coop::Net.host? && Coop::Net.connected? && !Coop::Battle.client_coop? && !Coop::Battle.pvp?
      Coop::Battle.clear_invite_pending
      auto = Coop::Battle.force_include_guest? || (Coop::Config.bool?("auto_join_battle") && Coop::Battle.partner_nearby_for_auto_join?)
      Coop::Battle.force_include_guest = false
      Coop::Battle.instance_variable_set(:@mode, :host)
      Coop::Battle.insert_guest_actor if auto
      take_snap = Coop::Battle.instance_variable_get(:@pending_takeover_snap)
      Coop::Battle.instance_variable_set(:@pending_takeover_snap, nil)
      if take_snap.is_a?(Hash)
        ($data_enemies ? (take_snap["e"] || []) : []).each_with_index do |d, idx|
          e = $game_troop.members[idx]
          next unless e
          eid = d["eid"].to_i
          e.transform(eid) if eid > 0 && e.enemy_id != eid && $data_enemies[eid]
          e.hp = [[d["hp"].to_i, 0].max, e.mhp].min
          e.mp = [[d["mp"].to_i, 0].max, e.mmp].min
          e.tp = [[d["tp"].to_i, 0].max, e.max_tp].min
          d["hid"].to_i == 1 ? e.hide : e.appear
          e.coop_sync_states(d["st"] || [])
        end
        if (pd = (take_snap["p"] || [])[0]) && (ga = Coop::Battle.guest_actor)
          ga.hp = [[pd["hp"].to_i, 0].max, ga.mhp].min
          ga.mp = [[pd["mp"].to_i, 0].max, ga.mmp].min
          ga.tp = [[pd["tp"].to_i, 0].max, ga.max_tp].min
          ga.coop_sync_states(pd["st"] || [])
        end
      end
      is_tk = !!Coop::Battle.instance_variable_get(:@is_takeover_battle)
      Coop::Battle.instance_variable_set(:@is_takeover_battle, false)
      coop_sb_start
      tid = $game_troop.instance_variable_get(:@troop_id) || 1
      payload = Coop::Battle.build_bat_start_payload(tid, BattleManager.can_escape?, BattleManager.instance_variable_get(:@can_lose) == true, is_tk)
      if auto
        Coop::Net.send_msg("BAT_START", payload)
      else
        Coop::Net.send_msg("BAT_INVITE", payload)
      end
      BattleManager.judge_win_loss if $game_troop && $game_troop.alive_members.empty?
      return
    elsif Coop::Net.client? && Coop::Net.connected? && !Coop::Battle.client_coop? && !Coop::Battle.pvp?
      coop_sb_start
      Coop::MapSync.send_position(true) if defined?(Coop::MapSync)
      tid = $game_troop.instance_variable_get(:@troop_id) || 1
      Coop::Net.send_msg("BAT_CLIENT_SOLO", {
        "tid" => tid,
        "esc" => BattleManager.can_escape?,
        "lose" => BattleManager.instance_variable_get(:@can_lose) == true,
        "bb1" => ($game_map ? $game_map.battleback1_name.to_s : ""),
        "bb2" => ($game_map ? $game_map.battleback2_name.to_s : ""),
        "nick" => Coop::Config.nick
      })
      return
    end
    coop_sb_start
  end

  alias coop_sb_battle_start battle_start
  def battle_start
    if Coop::Battle.client_coop?
      if $game_temp.battle_equip
        refresh_status
        @status_window.unselect
        @status_window.open
        $game_temp.battle_equip = false
        Coop::State.send_hero_sync
        coop_open_client_turn_menu
      else
        $game_system.battle_count += 1
        $game_party.on_battle_start
        $game_troop.on_battle_start
        refresh_status
        @status_window.open
      end
      return
    end
    was_be = $game_temp && $game_temp.respond_to?(:battle_equip) && $game_temp.battle_equip
    coop_sb_battle_start
    Coop::State.send_hero_sync if was_be && Coop::Battle.host_coop?
  end

  alias coop_sb_update update
  def update
    if Coop::Battle.client_coop?
      Scene_Base.instance_method(:update).bind(self).call
      $game_timer.update
      $game_troop.update
      @spriteset.update
      update_info_viewport
      update_message_open
      coop_client_battle_tick
      return
    end
    coop_sb_update
  end

  def coop_client_battle_tick
    # Проверяем завершение боя от Хоста
    if (end_pkt = Coop::Battle.pop_client_end)
      coop_client_finish_battle(end_pkt)
      return
    end

    # Проигрываем действия от Хоста
    while (act = Coop::Battle.pop_client_act)
      coop_client_play_action(act)
      if (end_pkt2 = Coop::Battle.pop_client_end)
        coop_client_finish_battle(end_pkt2)
        return
      end
    end

    # Если сейчас наш ход и окна ещё не открыты
    if Coop::Battle.client_my_turn? && !@actor_command_window.active &&
       !@skill_window.active && !@item_window.active &&
       !@actor_window.active && !@enemy_window.active
      coop_open_client_turn_menu
    end
  end

  if method_defined?(:refresh_status)
    alias coop_sb_refresh_status refresh_status
    def refresh_status
      return unless @status_window
      coop_sb_refresh_status
    end
  end

  if method_defined?(:subject)
    alias coop_sb_subject subject
    def subject
      r = coop_sb_subject
      return r if r
      if Coop::Battle.client_coop?
        idx = BattleManager.instance_variable_get(:@actor_index)
        a = idx ? BattleManager.actor : nil
        return a || ($game_party ? $game_party.members[0] : nil)
      end
      nil
    end
  end

  def coop_open_client_turn_menu
    actor = $game_party.members[0]
    return unless actor
    actor.ap = ATB::MAX_AP if actor.respond_to?(:ap) && actor.ap < ATB::MAX_AP
    BattleManager.instance_variable_set(:@actor_index, 0)
    BattleManager.instance_variable_set(:@action_battler, actor)
    @subject = actor
    actor.make_actions
    @status_window.select(0)
    @actor_command_window.setup(actor)
  end

  alias coop_sb_prior_command prior_command
  def prior_command
    if Coop::Battle.client_coop?
      coop_open_client_turn_menu
      return
    end
    coop_sb_prior_command
  end

  def coop_client_play_action(pkt)
    subj = Coop::Battle.ref_to_battler(pkt["subj"], true)
    @subject = subj || BattleManager.actor || ($game_party ? $game_party.members[0] : nil)
    BattleManager.instance_variable_set(:@action_battler, @subject)
    item = pkt["kind"] == "item" ? $data_items[pkt["id"].to_i] : $data_skills[pkt["id"].to_i]
    tgts = (pkt["tgts"] || []).collect { |r| Coop::Battle.ref_to_battler(r, true) }.compact

    @actor_command_window.close
    @party_command_window.close

    if subj && item
      subj.sprite_effect_type = :whiten
      @log_window.display_use_item(subj, item)
      if tgts.any?
        anim_id = item.animation_id
        if anim_id < 0
          if subj.actor?
            show_normal_animation(tgts, subj.atk_animation_id1, false)
            show_normal_animation(tgts, subj.atk_animation_id2, true)
          else
            Sound.play_enemy_attack
            abs_wait_short
          end
        else
          show_normal_animation(tgts, anim_id)
        end
        @log_window.wait
        wait_for_animation
      end
    end

    (pkt["hits"] || []).each do |h|
      t = Coop::Battle.ref_to_battler(h["t"], true)
      next unless t
      hit_item = (h["k"] == "item" ? $data_items[h["id"].to_i] : $data_skills[h["id"].to_i]) || item
      if h["tag"] == "counter"
        c_subj = Coop::Battle.ref_to_battler(h["s"], true)
        @log_window.display_counter(c_subj || t, item)
      end
      t.result.clear
      t.result.used = true
      t.result.missed = (h["miss"] == true)
      t.result.evaded = (h["evd"] == true)
      t.result.critical = (h["crit"] == true)
      t.result.hp_damage = h["hp_d"].to_i
      t.result.mp_damage = h["mp_d"].to_i
      t.result.tp_damage = h["tp_d"].to_i
      t.result.added_states = (h["add_st"] || []).collect { |id| id.to_i }
      t.result.removed_states = (h["rem_st"] || []).collect { |id| id.to_i }
      if t.result.hit?
        if t.result.hp_damage != 0
          t.hp = [[t.hp - t.result.hp_damage, 0].max, t.mhp].min
        end
        if t.result.hp_damage > 0
          t.perform_damage_effect
        elsif t.result.hp_damage < 0
          Sound.play_recovery
        end
      elsif t.result.missed
        Sound.play_miss
      else
        Sound.play_evasion
      end
      @log_window.display_action_results(t, hit_item)
      refresh_status
    end
  rescue Exception => e
    Coop.log("coop_client_play_action error: #{e.message}")
  ensure
    if pkt && pkt["snap"]
      Coop::Battle.apply_battlers_snapshot(pkt["snap"])
      refresh_status
      refresh_ap
    end
    @log_window.wait_and_clear if @log_window
  end

  def coop_client_finish_battle(pkt)
    res = pkt["res"].to_i
    emap = pkt["emap"].to_i
    eid = pkt["eid"].to_i
    if eid <= 0
      ev = Coop::Battle.active_battle_event
      if ev && ev[1].to_i > 0
        emap = ev[0].to_i
        eid = ev[1].to_i
      end
    end
    Coop::Battle.mark_event_cooldown(emap, eid, Coop::Battle::MOB_COOLDOWN_SEC) if eid > 0
    if pkt["pvp"] == true
      BattleManager.replay_bgm_and_bgs
      if res == 2
        BattleManager.play_battle_end_me
        $game_message.add("Победа в дуэли!")
        wait_for_message
      elsif res == 0
        $game_message.add("Вы проиграли дуэль...")
        wait_for_message
      end
      Coop::PvP.restore_after_duel
      SceneManager.return
      BattleManager.battle_end(res)
      return
    end
    if res == 0
      Coop::Battle.set_defeat_grace(3.0)
      BattleManager.play_battle_end_me
      BattleManager.replay_bgm_and_bgs
      $game_message.add(sprintf(Vocab::Victory, $game_party.name))
      exp = pkt["exp"].to_i
      gold = pkt["gold"].to_i
      if exp > 0
        $game_message.add('\.' + sprintf(Vocab::ObtainExp, exp))
      end
      if gold > 0
        $game_message.add('\.' + sprintf(Vocab::ObtainGold, gold))
        $game_party.gain_gold(gold)
      end
      wait_for_message
      (pkt["drops"] || []).each do |k, did|
        it = k == "w" ? $data_weapons[did.to_i] : (k == "a" ? $data_armors[did.to_i] : $data_items[did.to_i])
        if it
          $game_party.gain_item(it, 1) unless Coop::State.sync_item?(it)
          $game_message.add(sprintf(Vocab::ObtainItem, it.name))
        end
      end
      wait_for_message
      hero = Coop::State.local_hero_actor
      hero.gain_exp(exp) if hero && exp > 0
      wait_for_message
      SceneManager.return
      BattleManager.battle_end(0)
    elsif res == 1
      Coop::Battle.set_defeat_grace(3.0)
      BattleManager.replay_bgm_and_bgs
      SceneManager.return
      BattleManager.battle_end(1)
    else
      Coop::Battle.set_defeat_grace(5.0)
      had_ev = !BattleManager.instance_variable_get(:@event_proc).nil?
      $game_message.add(sprintf(Vocab::Defeat, $game_party.name))
      wait_for_message
      if pkt["lose"] == true
        BattleManager.revive_battle_members
        BattleManager.replay_bgm_and_bgs
        SceneManager.return
        BattleManager.battle_end(2)
        Coop::Battle.schedule_defeat_respawn
      else
        SceneManager.goto(Scene_Gameover)
        BattleManager.battle_end(2)
      end
    end
  end

  # Перехват команд Клиента (вместо локальной симуляции отправляем на Хост)
  alias coop_sb_next_command next_command
  def next_command
    if Coop::Battle.client_coop?
      actor = BattleManager.actor
      act = actor ? actor.input : nil
      if act && act.item
        is_quick = !!(@hzm_vxa_quickSkill_skill && @hzm_vxa_quickSkill_skill.hzm_vxa_note_match(HZM_VXA::QuickSkill::QUICK_KEYS))
        @hzm_vxa_quickSkill_skill = nil
        kind = act.item.is_a?(RPG::Item) ? "item" : "skill"
        if kind == "item"
          $game_party.consume_item(act.item)
          if is_quick && defined?(HZM_VXA::QuickSkill) && HZM_VXA::QuickSkill::ITEM_COUNT_PARTY
            $game_party.hzm_vxa_quickSkill_can_use_item ||= []
            $game_party.hzm_vxa_quickSkill_can_use_item.push(act.item.id)
          end
        elsif is_quick
          qarr = actor.instance_variable_get(:@hzm_vxa_quickSkill_can_use_skill)
          unless qarr
            qarr = []
            actor.instance_variable_set(:@hzm_vxa_quickSkill_can_use_skill, qarr)
          end
          qarr << act.item.id
        end
        if kind == "skill" && actor.respond_to?(:count_cool_time)
          actor.count_cool_time(act.item)
        end
        Coop::Net.send_msg("BAT_INPUT", {
          "kind" => kind,
          "id" => act.item.id,
          "tgt" => act.target_index,
          "quick" => is_quick
        })
      else
        Coop::Net.send_msg("BAT_INPUT", { "kind" => "guard", "id" => 2, "tgt" => 0, "quick" => false })
      end
      Coop::Battle.instance_variable_set(:@client_my_turn, false)
      @actor_command_window.close
      @status_window.unselect
      return
    end
    coop_sb_next_command
  end

  alias coop_sb_command_escape command_escape
  def command_escape
    if Coop::Battle.client_coop?
      Coop::Net.send_msg("BAT_INPUT", { "kind" => "escape" })
      Coop::Battle.instance_variable_set(:@client_my_turn, false)
      @actor_command_window.close
      @party_command_window.close
      @status_window.unselect
      return
    end
    coop_sb_command_escape
  end

  alias coop_sb_on_enemy_ok on_enemy_ok
  def on_enemy_ok
    if Coop::Battle.client_coop? && (@enemy_window.nil? || @enemy_window.enemy.nil?)
      Sound.play_buzzer
      on_enemy_cancel
      return
    end
    coop_sb_on_enemy_ok
  end

  alias coop_sb_on_actor_ok on_actor_ok
  def on_actor_ok
    if Coop::Battle.client_coop? && (@actor_window.nil? || @actor_window.index.to_i < 0 || $game_party.battle_members[@actor_window.index.to_i].nil?)
      Sound.play_buzzer
      on_actor_cancel
      return
    end
    coop_sb_on_actor_ok
  end

  # Безопасный выход из ATB/wait-циклов при смене сцены (F5-захват, побег, конец боя)
  alias coop_sb_start_party_cmd_sel start_party_command_selection
  def start_party_command_selection
    Coop::Battle.instance_variable_set(:@remote_item_override, false)
    return if scene_changing?
    @coop_in_party_cmd_sel = true
    catch(:coop_abort_party_sel) do
      coop_sb_start_party_cmd_sel
    end
  ensure
    @coop_in_party_cmd_sel = false
  end

  alias coop_sb_update_for_wait update_for_wait
  def update_for_wait
    if scene_changing?
      throw :coop_abort_party_sel if @coop_in_party_cmd_sel
      return
    end
    coop_sb_update_for_wait
    if scene_changing?
      throw :coop_abort_party_sel if @coop_in_party_cmd_sel
    end
  end

  alias coop_sb_wait wait
  def wait(duration)
    return if scene_changing?
    coop_sb_wait(duration)
  end

  alias coop_sb_abs_wait abs_wait
  def abs_wait(duration)
    return if scene_changing?
    coop_sb_abs_wait(duration)
  end

  def wait_for_message
    return if scene_changing?
    @message_window.update if @message_window
    update_for_wait while $game_message.visible && !scene_changing?
  end

  def wait_for_animation
    return if scene_changing?
    update_for_wait
    update_for_wait while @spriteset.animation? && !scene_changing?
  end

  def wait_for_effect
    return if scene_changing?
    update_for_wait
    update_for_wait while @spriteset.effect? && !scene_changing?
  end

  # У Хоста: во время ожидания AP шлём тики, а при ходе Актора 191 ждём ввод от Клиента
  alias coop_sb_battlers_frame_update battlers_frame_update
  def battlers_frame_update
    coop_sb_battlers_frame_update
    Coop::Battle.send_ap_tick if Coop::Battle.host_coop?
  end

  alias coop_sb_start_actor_cmd start_actor_command_selection
  def start_actor_command_selection
    if Coop::Battle.host_coop? && BattleManager.actor && BattleManager.actor.id == Coop::REMOTE_ACTOR_HOST
      @status_window.select(BattleManager.actor.index)
      @party_command_window.close
      @actor_command_window.close
      pkt = Coop::Battle.wait_for_remote_turn(self)
      if pkt == :ended
        return
      elsif pkt.nil?
        # Отвалился напарник — авто-защита и продолжение боя
        BattleManager.actor.input.set_guard if BattleManager.actor
        turn_start
        return
      end
      kind = pkt["kind"].to_s
      if kind == "escape"
        command_escape
        return
      end
      actor = BattleManager.actor
      if kind == "item"
        actor.input.set_item(pkt["id"].to_i)
      elsif kind == "skill"
        actor.input.set_skill(pkt["id"].to_i)
      else
        actor.input.set_guard
      end
      actor.input.target_index = Coop::Battle.adjust_client_target_idx(actor.input, pkt["tgt"].to_i)
      @remote_action_pending = (kind == "item")
      Coop::Battle.instance_variable_set(:@remote_item_override, (kind == "item"))
      turn_start
      return
    end
    coop_sb_start_actor_cmd
  end

  def coop_run_subject_action(actor)
    @subject = actor
    @remote_action_pending = (actor.current_action && actor.current_action.item.is_a?(RPG::Item))
    if actor.current_action
      actor.current_action.prepare
      if actor.current_action.valid?
        @status_window.open
        execute_action
      end
    end
    process_event
    @remote_action_pending = false
  end

  # Хуки записи каждого боевого действия Хоста для трансляции Клиенту
  alias coop_sb_execute_action execute_action
  def execute_action
    if Coop::Battle.host_coop? && @subject && @subject.current_action && @subject.current_action.item
      item = @subject.current_action.item
      Coop::Battle.begin_record_action(@subject, item)
      is_remote_item = (((@subject.actor? && @subject.id == Coop::REMOTE_ACTOR_HOST) || @subject.is_a?(Game_PvpEnemy)) && item.is_a?(RPG::Item))
      Coop::Battle.instance_variable_set(:@skip_consume_item, true) if is_remote_item
      begin
        coop_sb_execute_action
      ensure
        Coop::Battle.instance_variable_set(:@skip_consume_item, false) if is_remote_item
      end
      Coop::Battle.flush_record_action
    else
      coop_sb_execute_action
    end
  end

  alias coop_sb_show_animation show_animation
  def show_animation(targets, animation_id)
    Coop::Battle.record_targets(targets) if Coop::Battle.host_coop?
    coop_sb_show_animation(targets, animation_id)
  end

  alias coop_sb_apply_item_effects apply_item_effects
  def apply_item_effects(target, item)
    coop_sb_apply_item_effects(target, item)
    Coop::Battle.record_hit(@subject, target, item, "normal") if Coop::Battle.host_coop?
  end

  alias coop_sb_invoke_counter invoke_counter_attack
  def invoke_counter_attack(target, item)
    coop_sb_invoke_counter(target, item)
    if Coop::Battle.host_coop?
      atk_sk = $data_skills[target.attack_skill_id]
      Coop::Battle.record_hit(target, @subject, atk_sk, "counter")
    end
  end

  alias coop_sb_process_action_end process_action_end
  def process_action_end
    Coop::Battle.instance_variable_set(:@remote_item_override, false)
    coop_sb_process_action_end
    if Coop::Battle.host_coop? && Coop::Net.connected?
      Coop::Net.send_msg("BAT_SNAP", { "snap" => Coop::Battle.snapshot_battlers })
    end
  end

  if method_defined?(:process_event)
    alias coop_sb_process_event process_event
    def process_event
      coop_sb_process_event
      if Coop::Battle.host_coop? && Coop::Net.connected?
        Coop::Net.send_msg("BAT_SNAP", { "snap" => Coop::Battle.snapshot_battlers })
      end
    end
  end
end

class Window_BattleItem < Window_ItemList
  alias coop_wbi_enable? enable?
  def enable?(item)
    return false unless item
    if Coop::Battle.client_coop?
      ab = BattleManager.action_battler || ($game_party ? $game_party.members[0] : nil)
      BattleManager.instance_variable_set(:@action_battler, ab) if BattleManager.action_battler.nil? && ab
      return ab ? ab.usable?(item) : false
    elsif BattleManager.action_battler.nil?
      ab = ($game_party ? $game_party.members[0] : nil)
      return ab ? ab.usable?(item) : false
    end
    coop_wbi_enable?(item)
  end
end

#==============================================================================
# ■ Временный инвиз / защита от повторного нападения моба (15 сек после боя)
#==============================================================================
class Game_Event < Game_Character
  alias coop_mob_transparent transparent
  def transparent
    if $game_map && Coop::Battle.event_on_cooldown?($game_map.map_id, @id)
      return true
    end
    coop_mob_transparent
  end

  alias coop_mob_start start
  def start
    if $game_map && Coop::Battle.event_on_cooldown?($game_map.map_id, @id)
      return
    end
    if Coop::Battle.defeat_grace? && respond_to?(:active_symbol_encount?) && active_symbol_encount?
      return
    end
    coop_mob_start
  end

  alias coop_mob_check_touch check_event_trigger_touch
  def check_event_trigger_touch(x, y)
    if ($game_map && Coop::Battle.event_on_cooldown?($game_map.map_id, @id)) || Coop::Battle.defeat_grace?
      return
    end
    coop_mob_check_touch(x, y)
  end

  if method_defined?(:update_symbol_reaction)
    alias coop_mob_update_symbol_reaction update_symbol_reaction
    def update_symbol_reaction
      if ($game_map && Coop::Battle.event_on_cooldown?($game_map.map_id, @id)) || Coop::Battle.defeat_grace?
        @forming = false
        return
      end
      coop_mob_update_symbol_reaction
    end
  end
end
