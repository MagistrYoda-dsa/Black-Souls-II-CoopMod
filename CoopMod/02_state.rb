# encoding: utf-8
#==============================================================================
# ■ CoopMod/02_state.rb — Общий сюжет: свитчи, переменные, ключевые предметы, ковенанты
#==============================================================================

module Coop
  module State
    # Переключатели, которые принадлежат конкретному игроку, а не общему сюжету
    LOCAL_SWITCHES = {}
    ([1, 2, 3, 4, 5, 7, 8, 11, 12, 13, 18, 19, 20, 22, 23, 24, 25, 26,
      28, 29, 30, 67, 69, 72, 73, 74, 94, 97, 99, 102, 107, 108, 109, 167,
      390, 426, 522, 675, 676, 859] +
     (31..40).to_a + (61..66).to_a + (656..660).to_a + (665..670).to_a +
     (781..791).to_a + (846..858).to_a + (947..993).to_a + (1051..1057).to_a).each do |sid|
      LOCAL_SWITCHES[sid] = true
    end

    MAP_TMP_SWITCHES = {}
    ((31..40).to_a + [781, 782, 783, 784]).each { |sid| MAP_TMP_SWITCHES[sid] = true }

    SEN_SWITCHES = { 14 => true, 15 => true, 16 => true }

    # Переменные, которые принадлежат конкретному игроку или временному кэшу инвентаря
    LOCAL_VARIABLES = {}
    ([1, 2, 3, 4, 5, 6, 7, 12, 13, 14, 15, 17, 19, 21, 22, 23, 24,
      26, 27, 28, 29, 30, 31, 33, 39, 42, 54, 55, 60, 63, 64, 65, 85, 119, 120, 123,
      870, 874, 892, 893, 894, 898] + (101..108).to_a + (124..865).to_a + (909..1020).to_a).each do |vid|
      LOCAL_VARIABLES[vid] = true
    end

    STORY_KEY_ITEM_IDS = { 47 => true, 71 => true } # Мастер-ключ, Ключ кролика
    INTRO_MAPS = { 185 => true, 7 => true, 110 => true, 97 => true }
    ENDING_MAPS = { 121 => true, 187 => true, 188 => true, 192 => true, 374 => true, 387 => true, 388 => true, 389 => true, 391 => true }
    REVERSE_ROUTE_MAPS = { 49 => true, 178 => true, 179 => true, 189 => true, 194 => true, 273 => true, 370 => true, 374 => true, 390 => true }

    @suppress_broadcast = false
    @pending_hello = nil
    @awaiting_ng_plus = false
    @pending_ng_plus_flag = false
    @in_world = false
    @remote_ready = false
    @prev_in_intro = nil
    @remote_hero = {}
    @shared_bonfire = { "map" => 0, "x" => 0, "y" => 0, "name" => "" }
    @remote_pos = {
      "map_id" => 0,
      "map_name" => "",
      "x" => 0,
      "y" => 0,
      "dir" => 2,
      "char_name" => "",
      "char_index" => 0,
      "name" => "Напарник",
      "hp" => 1,
      "mhp" => 1,
      "mp" => 0,
      "mmp" => 0,
      "lv" => 1,
      "in_battle" => false,
      "troop_id" => 0,
      "can_escape" => true,
      "can_lose" => false,
      "battle_map" => 0,
      "bb1" => "",
      "bb2" => ""
    }

    def self.in_world?; @in_world; end
    def self.in_world=(v); @in_world = !!v; end
    def self.remote_pos; @remote_pos; end
    def self.remote_hero; @remote_hero; end
    def self.remote_ready?; @remote_ready; end
    def self.remote_ready=(v); @remote_ready = !!v; end
    def self.pending_hello; @pending_hello; end
    def self.pending_hello=(v); @pending_hello = v; end
    def self.shared_bonfire; @shared_bonfire; end

    def self.set_shared_bonfire(mid, x, y, name = nil)
      mid = mid.to_i
      return if mid <= 0 || intro_map?(mid)
      nm = (name && !name.to_s.empty?) ? name.to_s : current_map_name(mid)
      @shared_bonfire = { "map" => mid, "x" => x.to_i, "y" => y.to_i, "name" => nm }
    end

    def self.apply_bonfire_vars(mid, x, y)
      return unless $game_variables && mid.to_i > 0
      without_broadcast do
        $game_variables[29] = x.to_i
        $game_variables[30] = y.to_i
        $game_variables[31] = mid.to_i
      end
      set_shared_bonfire(mid, x, y)
    end

    def self.intro_map?(map_id = nil)
      mid = map_id || ($game_map ? $game_map.map_id : 0)
      INTRO_MAPS[mid] == true
    end

    def self.ending_map?(map_id = nil)
      mid = map_id || ($game_map ? $game_map.map_id : 0)
      ENDING_MAPS[mid] == true
    end

    def self.reverse_route_map?(map_id = nil)
      mid = map_id || ($game_map ? $game_map.map_id : 0)
      REVERSE_ROUTE_MAPS[mid] == true
    end

    def self.reset_session
      @suppress_broadcast = false
      @pending_hello = nil
      @awaiting_ng_plus = false
      @pending_ng_plus_flag = false
      @remote_ready = false
      @prev_in_intro = nil
      @remote_hero = {}
      @shared_bonfire = { "map" => 0, "x" => 0, "y" => 0, "name" => "" }
      @remote_pos["map_id"] = 0
      @remote_pos["in_battle"] = false
      @remote_pos["troop_id"] = 0
    end

    def self.mark_ng_plus_started
      @pending_ng_plus_flag = true
    end

    def self.in_intro?
      return true if intro_map?
      return true if $game_switches && !$game_switches[102]
      false
    end

    def self.mark_intro_done
      @prev_in_intro = false
    end

    def self.ensure_player_visible
      return unless $game_player
      $game_player.transparent = false if $game_player.vehicle.nil?
      $game_player.instance_variable_set(:@opacity, 255)
      $game_player.refresh
    end

    def self.check_intro_transition
      cur = in_intro?
      if @prev_in_intro == true && !cur && @in_world
        ensure_player_visible
        @prev_in_intro = false
        if Coop::Net.connected?
          if Coop::Net.host?
            send_hello_state
            send_hero_sync
          else
            if @pending_hello
              msg = @pending_hello
              @pending_hello = nil
              apply_hello_state(msg)
            end
            Coop::Net.send_msg("REQ_RESYNC")
            send_hero_sync
          end
          Coop::MapSync.send_position(true) if defined?(Coop::MapSync)
        end
      elsif @prev_in_intro.nil?
        @prev_in_intro = cur
      else
        @prev_in_intro = cur
      end
    end

    def self.without_broadcast
      prev = @suppress_broadcast
      @suppress_broadcast = true
      yield
    ensure
      @suppress_broadcast = prev
    end

    def self.suppress?; @suppress_broadcast; end

    def self.sync_switch?(id)
      return false if id.nil? || id <= 0
      return false if LOCAL_SWITCHES[id]
      return false if SEN_SWITCHES[id] && !Coop::Config.bool?("sync_sen")
      true
    end

    def self.sync_variable?(id)
      return false if id.nil? || id <= 0
      return false if LOCAL_VARIABLES[id]
      return false if id == 38 && !Coop::Config.bool?("sync_sen")
      true
    end

    def self.sync_self_switch?(key)
      return false unless key.is_a?(Array) && key.size == 3
      mid = key[0].to_i
      eid = key[1].to_i
      return false if INTRO_MAPS[mid]
      # Чеширская кошечка в Кроличьей норе (карта 51, событие 95) — награда и сцена для каждого игрока
      return false if mid == 51 && eid == 95
      true
    end

    def self.sync_item?(item)
      return false unless item.is_a?(RPG::Item)
      item.itype_id == 2 || STORY_KEY_ITEM_IDS[item.id] == true
    end

    def self.local_hero_actor
      aid = $game_variables ? $game_variables[14].to_i : 0
      if aid > 0 && $game_actors && $game_actors[aid]
        return $game_actors[aid]
      end
      return $game_party.all_members[0] if $game_party && !$game_party.all_members.empty?
      nil
    end

    def self.current_map_name(map_id = nil)
      mid = map_id || ($game_map ? $game_map.map_id : 0)
      return "" if mid <= 0
      if $game_map && $game_map.map_id == mid
        dn = $game_map.display_name.to_s.strip
        return dn unless dn.empty?
      end
      if $data_mapinfos && $data_mapinfos[mid]
        nm = $data_mapinfos[mid].name.to_s.strip
        return nm unless nm.empty?
      end
      "Карта ##{mid}"
    end

    def self.build_hero_snapshot
      actor = local_hero_actor
      return {} unless actor
      equips = actor.equips.collect { |eq|
        if eq.nil?
          nil
        elsif eq.is_a?(RPG::Weapon)
          ["w", eq.id]
        elsif eq.is_a?(RPG::Armor)
          ["a", eq.id]
        else
          nil
        end
      }
      skills = actor.skills.collect { |s| s.id }
      pplus = (0..7).collect { |i| actor.param_plus(i) }
      cov_p = Array.new(8, 0)
      cov_sids = []
      if actor.respond_to?(:has_spirit?) && actor.has_spirit? && defined?(Spirits)
        actor.partners_objs.each do |sp|
          next unless sp
          8.times { |i| cov_p[i] += Spirits.affinity_param(sp.org_param(i), actor.id, sp.spirit_id) }
          cov_sids.push(sp.spirit_id) if sp.spirit_id.to_i > 0
        end
      end
      {
        "nick" => Coop::Config.nick,
        "name" => actor.name.to_s,
        "base_actor_id" => actor.id,
        "class_id" => actor.class_id,
        "level" => actor.level,
        "exp" => actor.exp,
        "hp" => actor.hp,
        "mhp" => actor.mhp,
        "mp" => actor.mp,
        "mmp" => actor.mmp,
        "tp" => actor.tp,
        "char_name" => actor.character_name.to_s,
        "char_index" => actor.character_index,
        "face_name" => actor.face_name.to_s,
        "face_index" => actor.face_index,
        "equips" => equips,
        "skills" => skills,
        "pplus" => pplus,
        "cov_p" => cov_p,
        "cov_sids" => cov_sids
      }
    end

    def self.send_hero_sync
      return unless Coop::Net.connected? && @in_world
      snap = build_hero_snapshot
      return if snap.empty?
      Coop::Net.send_msg("HERO", { "h" => snap })
    end

    def self.apply_remote_hero(snap, slot_id)
      return unless snap.is_a?(Hash) && $data_actors && $game_actors
      @remote_hero = snap
      # Настраиваем базовый шаблон в $data_actors[slot_id] и слоты экипировки
      if defined?(RGSSLAB::Equipment_Slots_Extension::EQUIP_SLOTS_ARRAY)
        RGSSLAB::Equipment_Slots_Extension::EQUIP_SLOTS_ARRAY[slot_id] = [1, 2, 3, 4, 4, 4, 4]
      end
      tpl = $data_actors[slot_id]
      base_tpl = $data_actors[snap["base_actor_id"].to_i]
      raw_nm = snap["name"].to_s.strip
      disp_name = (raw_nm.empty? || raw_nm == "-") ? snap["nick"].to_s : snap["name"].to_s
      disp_name = "Напарник" if disp_name.to_s.strip.empty?
      if tpl
        tpl.name = disp_name
        tpl.class_id = [snap["class_id"].to_i, 1].max
        tpl.character_name = snap["char_name"].to_s
        tpl.character_index = snap["char_index"].to_i
        tpl.face_name = snap["face_name"].to_s
        tpl.face_index = snap["face_index"].to_i
        tpl.features = base_tpl.features.clone if base_tpl && base_tpl.respond_to?(:features)
      end
      actor = $game_actors[slot_id]
      return unless actor
      actor.name = disp_name
      actor.change_class([snap["class_id"].to_i, 1].max, false) if actor.class_id != [snap["class_id"].to_i, 1].max
      actor.set_graphic(snap["char_name"].to_s, snap["char_index"].to_i, snap["face_name"].to_s, snap["face_index"].to_i)
      lv = [snap["level"].to_i, 1].max
      actor.change_level(lv, false) if actor.level != lv

      # Синхронизируем слоты экипировки
      eqs = snap["equips"] || []
      actor.coop_force_equips(eqs) if actor.respond_to?(:coop_force_equips)

      # Синхронизируем дополнительные бонусы характеристик, ковенантов и изученные навыки
      pplus = snap["pplus"] || []
      actor.coop_force_param_plus(pplus) if actor.respond_to?(:coop_force_param_plus)
      actor.coop_force_covenants(snap["cov_p"] || [], snap["cov_sids"] || []) if actor.respond_to?(:coop_force_covenants)
      sk = snap["skills"] || []
      actor.coop_force_skills(sk) if actor.respond_to?(:coop_force_skills)
      actor.refresh

      actor.hp = [[snap["hp"].to_i, 0].max, actor.mhp].min
      actor.mp = [[snap["mp"].to_i, 0].max, actor.mmp].min
      actor.tp = [[snap["tp"].to_i, 0].max, actor.max_tp].min
    rescue Exception => e
      Coop.log("apply_remote_hero error: #{e.message}")
    end

    def self.build_hello_state
      sw = {}
      if $game_switches
        (1..1200).each do |id|
          sw[id.to_s] = true if sync_switch?(id) && $game_switches[id]
        end
      end
      vr = {}
      if $game_variables
        (1..1050).each do |id|
          next unless sync_variable?(id)
          val = $game_variables[id]
          vr[id.to_s] = val if val != 0
        end
      end
      ssw = []
      if $game_self_switches
        raw = $game_self_switches.instance_variable_get(:@data) || {}
        raw.each do |k, v|
          ssw.push(k) if v == true && sync_self_switch?(k)
        end
      end
      kit = {}
      if $game_party && $data_items
        $game_party.items.each do |it|
          if sync_item?(it)
            cnt = $game_party.item_number(it)
            kit[it.id.to_s] = cnt if cnt > 0
          end
        end
      end
      spirits = []
      if $game_party && $game_party.respond_to?(:spirit_num)
        sp_arr = $game_party.instance_variable_get(:@spirits)
        spirits = sp_arr.clone if sp_arr.is_a?(Array)
      end
      actor = local_hero_actor
      bf_m = $game_variables ? $game_variables[31].to_i : 0
      bf_x = $game_variables ? $game_variables[29].to_i : 0
      bf_y = $game_variables ? $game_variables[30].to_i : 0
      set_shared_bonfire(bf_m, bf_x, bf_y) if bf_m > 0
      m5_sw = {}
      if $game_switches
        MAP_TMP_SWITCHES.keys.each { |sid| m5_sw[sid.to_s] = true if $game_switches[sid] }
      end
      {
        "in_game" => @in_world,
        "intro_done" => ($game_switches ? $game_switches[102] : false),
        "host_sw28" => ($game_switches ? $game_switches[28] : false),
        "host_diff" => ($game_variables && $game_switches && !$game_switches[675] ? $game_variables[60].to_i : nil),
        "ng_plus" => @pending_ng_plus_flag,
        "host_nick" => Coop::Config.nick,
        "host_lv" => (actor ? actor.level : 1),
        "host_map" => ($game_map ? $game_map.map_id : 0),
        "host_map_name" => current_map_name,
        "host_x" => ($game_player ? $game_player.x : 0),
        "host_y" => ($game_player ? $game_player.y : 0),
        "bonfire_map" => @shared_bonfire["map"].to_i,
        "bonfire_x" => @shared_bonfire["x"].to_i,
        "bonfire_y" => @shared_bonfire["y"].to_i,
        "bonfire_name" => @shared_bonfire["name"].to_s,
        "m5_sw" => m5_sw,
        "sw" => sw,
        "vr" => vr,
        "ssw" => ssw,
        "kit" => kit,
        "spirits" => spirits,
        "hero" => build_hero_snapshot
      }
    end

    def self.apply_hello_state(msg)
      without_broadcast do
        if $game_switches
          sw_map = msg["sw"] || {}
          (1..1200).each do |id|
            next unless sync_switch?(id)
            $game_switches[id] = (sw_map[id.to_s] == true)
          end
        end
        if $game_variables
          vr_map = msg["vr"] || {}
          (1..1050).each do |id|
            next unless sync_variable?(id)
            $game_variables[id] = vr_map.key?(id.to_s) ? vr_map[id.to_s] : 0
          end
        end
        if $game_self_switches
          raw = $game_self_switches.instance_variable_get(:@data)
          raw.delete_if { |k, _| sync_self_switch?(k) } if raw.is_a?(Hash)
          (msg["ssw"] || []).each do |k|
            key = [k[0].to_i, k[1].to_i, k[2].to_s]
            $game_self_switches[key] = true if sync_self_switch?(key)
          end
        end
        if $game_party && $data_items
          kit = msg["kit"] || {}
          $data_items.each do |it|
            next unless it && sync_item?(it)
            target_n = (kit[it.id.to_s] || 0).to_i
            cur_n = $game_party.item_number(it)
            diff = target_n - cur_n
            $game_party.gain_item(it, diff) if diff != 0
          end
          if msg["spirits"].is_a?(Array) && $game_party.respond_to?(:add_spirit)
            cur_sp = ($game_party.instance_variable_get(:@spirits) || []).clone
            msg["spirits"].each { |sid| $game_party.add_spirit(sid.to_i) if sid.to_i > 0 }
            cur_sp.each do |old_sid|
              unless msg["spirits"].include?(old_sid)
                $game_party.remove_spirit(old_sid.to_i)
              end
            end
            if $game_party.respond_to?(:spirit_members)
              my_used = []
              $game_party.all_members.each do |m|
                next if m.respond_to?(:spirit?) && m.spirit?
                next if m.id == Coop::REMOTE_ACTOR_HOST || m.id == Coop::REMOTE_ACTOR_CLIENT
                ps = m.instance_variable_get(:@partners)
                my_used.concat(ps) if ps.is_a?(Array)
              end
              $game_party.spirit_members.each do |sp|
                next unless sp
                sp.remove_partner(0) if sp.has_partner? && !my_used.include?(sp.spirit_id)
              end
            end
          end
        end
        $game_map.need_refresh = true if $game_map
      end
      if msg["bonfire_map"].to_i > 0
        set_shared_bonfire(msg["bonfire_map"], msg["bonfire_x"], msg["bonfire_y"], msg["bonfire_name"])
      elsif msg["ng_plus"] == true
        @shared_bonfire = { "map" => 0, "x" => 0, "y" => 0, "name" => "" }
      end
      if msg["ng_plus"] == true || @awaiting_ng_plus
        @awaiting_ng_plus = false
        without_broadcast do
          if $game_variables
            $game_variables[29] = msg["bonfire_map"].to_i > 0 ? msg["bonfire_x"].to_i : 20
            $game_variables[30] = msg["bonfire_map"].to_i > 0 ? msg["bonfire_y"].to_i : 60
            $game_variables[31] = msg["bonfire_map"].to_i > 0 ? msg["bonfire_map"].to_i : 1
            $game_variables[60] = msg["host_diff"].to_i unless msg["host_diff"].nil?
          end
          $game_switches[28] = false if $game_switches && msg["bonfire_map"].to_i <= 0
        end
        hm = msg["host_map"].to_i
        if hm > 0 && !intro_map?(hm) && SceneManager.scene_is?(Scene_Map) &&
           !$game_party.in_battle && $game_player
          $game_player.reserve_transfer(hm, msg["host_x"].to_i, msg["host_y"].to_i, 2)
          ensure_player_visible
        end
        Coop::HUD.toast("Новая Игра+ синхронизирована!") if defined?(Coop::HUD)
      elsif !msg["host_diff"].nil? && $game_variables && $game_switches && !$game_switches[675] && $game_variables[60].to_i == 0
        without_broadcast { $game_variables[60] = msg["host_diff"].to_i }
      end
      if (msg["host_sw28"] == true || msg["bonfire_map"].to_i > 0) && $game_switches && msg["ng_plus"] != true
        without_broadcast do
          $game_switches[28] = true
          $game_switches[127] = true
          $game_switches[128] = true
        end
      end
      if msg["m5_sw"].is_a?(Hash) && $game_switches
        without_broadcast do
          MAP_TMP_SWITCHES.keys.each { |sid| $game_switches[sid] = (msg["m5_sw"][sid.to_s] == true) }
        end
      end
      if msg["hero"].is_a?(Hash) && !msg["hero"].empty?
        apply_remote_hero(msg["hero"], Coop::Net.host? ? Coop::REMOTE_ACTOR_HOST : Coop::REMOTE_ACTOR_CLIENT)
        @remote_pos["name"] = msg["host_nick"].to_s unless msg["host_nick"].to_s.empty?
      end
      @remote_pos["map_id"] = msg["host_map"].to_i
      @remote_pos["map_name"] = msg["host_map_name"].to_s
      @remote_pos["x"] = msg["host_x"].to_i
      @remote_pos["y"] = msg["host_y"].to_i
      @remote_ready = true
    end

    def self.send_hello_state
      return unless Coop::Net.host? && Coop::Net.connected?
      pkt = build_hello_state
      @pending_ng_plus_flag = false
      Coop::Net.send_msg("HELLO_STATE", pkt)
    end

    # Быстрая настройка героя Клиента при подключении к сохранению Хоста
    def self.setup_client_hero(actor_id, nick, target_level)
      without_broadcast do
        $game_party.members.each { |m| $game_party.remove_actor(m.id) }
        $game_party.add_actor(actor_id)
        actor = $game_actors[actor_id]
        actor.name = nick unless nick.to_s.strip.empty?
        lv = [target_level.to_i, 1].max
        actor.change_level(lv, false) if lv > 1
        actor.recover_all
        $game_variables[14] = actor_id
        $game_variables[862] = actor_id
        $game_variables[6] = [actor_id - 1, 1].max
        $game_variables[38] = 100 if $game_variables[38].to_i <= 0 && !Coop::Config.bool?("sync_sen")
        if $game_variables[31].to_i <= 0
          $game_variables[31] = 1
          $game_variables[29] = 20
          $game_variables[30] = 60
        end
        $game_switches[102] = true
        $game_switches[19] = true
        $game_switches[22] = true
        $game_switches[25] = true
        # Свитчи класса (для совместимости с событиями BS2)
        origin_sw = { 2=>1, 3=>2, 4=>3, 5=>62, 6=>61, 7=>63, 8=>64, 9=>65, 10=>66 }
        sw = origin_sw[actor_id]
        $game_switches[sw] = true if sw
        # Базовые травы для лечения, если инвентарь пуст
        if $data_items && $data_items[1] && $game_party.item_number($data_items[1]) == 0
          $game_party.gain_item($data_items[1], 3)
        end
        ensure_player_visible
      end
    end

    def self.register_handlers
      Coop::Net.on("HELLO_STATE") do |msg|
        Coop.log("Received HELLO_STATE in_game=#{msg['in_game']} map=#{msg['host_map']} in_intro=#{in_intro?}")
        if @in_world
          if in_intro?
            @pending_hello = msg
          else
            apply_hello_state(msg)
            send_hero_sync
            Coop::HUD.toast("Синхронизация с Хостом завершена") if defined?(Coop::HUD)
          end
        else
          @pending_hello = msg
        end
      end

      Coop::Net.on("HERO") do |msg|
        h = msg["h"]
        next unless h.is_a?(Hash)
        slot = Coop::Net.host? ? Coop::REMOTE_ACTOR_HOST : Coop::REMOTE_ACTOR_CLIENT
        apply_remote_hero(h, slot)
        @remote_pos["name"] = h["nick"].to_s unless h["nick"].to_s.empty?
        @remote_pos["hp"] = h["hp"].to_i
        @remote_pos["mhp"] = [h["mhp"].to_i, 1].max
        @remote_pos["mp"] = h["mp"].to_i
        @remote_pos["mmp"] = h["mmp"].to_i
        @remote_pos["lv"] = [h["level"].to_i, 1].max
      end

      Coop::Net.on("SW") do |msg|
        next unless $game_switches
        next if @in_world && in_intro?
        id = msg["id"].to_i
        next unless sync_switch?(id)
        val = (msg["v"] == true)
        without_broadcast { $game_switches[id] = val }
      end

      Coop::Net.on("VR") do |msg|
        next unless $game_variables
        next if @in_world && in_intro?
        id = msg["id"].to_i
        next unless sync_variable?(id)
        without_broadcast { $game_variables[id] = msg["v"] }
      end

      Coop::Net.on("SSW") do |msg|
        next unless $game_self_switches
        next if @in_world && in_intro?
        key = [msg["m"].to_i, msg["e"].to_i, msg["c"].to_s]
        next unless sync_self_switch?(key)
        val = (msg["v"] == true)
        without_broadcast { $game_self_switches[key] = val }
      end

      Coop::Net.on("KIT") do |msg|
        next unless $game_party && $data_items
        next if @in_world && in_intro?
        it = $data_items[msg["id"].to_i]
        next unless it && sync_item?(it)
        target_cnt = msg["n"].to_i
        cur_cnt = $game_party.item_number(it)
        diff = target_cnt - cur_cnt
        if diff != 0
          without_broadcast { $game_party.gain_item(it, diff) }
          if diff > 0 && defined?(Coop::HUD)
            Coop::HUD.toast("[Сюжет] Получено: #{it.name}")
          end
        end
      end

      Coop::Net.on("SPIRIT") do |msg|
        next unless $game_party
        next if @in_world && in_intro?
        sid = msg["id"].to_i
        add = (msg["add"] == true)
        without_broadcast do
          if add && $game_party.respond_to?(:add_spirit)
            $game_party.add_spirit(sid)
          elsif !add && $game_party.respond_to?(:remove_spirit)
            $game_party.remove_spirit(sid)
          end
        end
      end

      Coop::Net.on("M5_SW") do |msg|
        next unless $game_switches
        next if @in_world && in_intro?
        id = msg["id"].to_i
        next unless MAP_TMP_SWITCHES[id]
        val = (msg["v"] == true)
        without_broadcast { $game_switches[id] = val }
      end

      Coop::Net.on("BONFIRE") do |msg|
        next unless $game_variables
        next if @in_world && in_intro?
        apply_bonfire_vars(msg["m"], msg["x"], msg["y"])
      end

      Coop::Net.on("REQ_RESYNC") do |_msg|
        send_hello_state if Coop::Net.host? && @in_world && !in_intro?
        send_hero_sync
      end

      Coop::Net.on("NG_PLUS") do |_msg|
        next unless Coop::Net.client?
        @awaiting_ng_plus = true
        Coop::HUD.toast("Хост начал Новую Игру+! Ожидайте синхронизации мира...") if defined?(Coop::HUD)
      end

      Coop::Net.on("ENDING_NOTICE") do |msg|
        nm = msg["name"].to_s
        txt = nm.empty? ? "Напарник перешёл к концовке! [F6] — смотреть вместе" : "Напарник открыл концовку (#{nm})! [F6] — смотреть вместе"
        Coop::HUD.toast(txt) if defined?(Coop::HUD)
      end
    end
  end

  def self.on_tcp_connected
    Coop::PvP.sync_toggle if defined?(Coop::PvP)
    return unless Coop::Net.connected?
    if Coop::Net.host?
      Coop::State.send_hello_state if Coop::State.in_world? && !Coop::State.in_intro?
      Coop::State.send_hero_sync if Coop::State.in_world?
      Coop::HUD.toast("Друг подключился! (#{Coop::Net.peer_ip})") if defined?(Coop::HUD) && Coop::State.in_world?
    else
      Coop::HUD.toast("Подключено к Хосту!") if defined?(Coop::HUD) && Coop::State.in_world?
      Coop::Net.send_msg("REQ_RESYNC") if Coop::State.in_world?
    end
  end

  def self.on_peer_disconnected(reason)
    Coop::State.remote_ready = false
    Coop::State.remote_pos["in_battle"] = false
    Coop::HUD.clear_h_act if defined?(Coop::HUD) && Coop::HUD.respond_to?(:clear_h_act)
    Coop::Dialogues.clear_current if defined?(Coop::Dialogues) && Coop::Dialogues.respond_to?(:clear_current)
    Coop::Battle.on_peer_disconnected if defined?(Coop::Battle)
    Coop::PvP.reset if defined?(Coop::PvP)
    Coop::Trade.cancel_trade("Связь потеряна") if defined?(Coop::Trade) && Coop::Trade.active?
    Coop::HUD.toast("Связь потеряна: #{reason}") if defined?(Coop::HUD) && Coop::State.in_world?
  end
end

Coop::State.register_handlers

#==============================================================================
# ■ Расширения Game_Actor для синхронизации экипировки, статов и навыков гостя
#==============================================================================
class Game_Actor < Game_Battler
  def coop_force_equips(eq_arr)
    @equips ||= []
    eq_arr.each_with_index do |spec, idx|
      @equips[idx] ||= Game_BaseItem.new
      if spec.is_a?(Array) && spec.size == 2
        kind, eid = spec[0], spec[1].to_i
        if kind == "w" && $data_weapons[eid]
          @equips[idx].object = $data_weapons[eid]
        elsif kind == "a" && $data_armors[eid]
          @equips[idx].object = $data_armors[eid]
        else
          @equips[idx].object = nil
        end
      else
        @equips[idx].object = nil
      end
    end
    refresh
  end

  def coop_force_param_plus(pplus)
    return unless pplus.is_a?(Array)
    @param_plus ||= Array.new(8, 0)
    8.times { |i| @param_plus[i] = pplus[i].to_i }
  end

  def coop_force_skills(skill_ids)
    return unless skill_ids.is_a?(Array)
    @skills = skill_ids.collect { |id| id.to_i }.uniq
  end

  def coop_force_covenants(cov_p, cov_sids)
    @coop_cov_params = cov_p.is_a?(Array) ? cov_p.collect { |v| v.to_i } : nil
    @coop_cov_spirit_ids = cov_sids.is_a?(Array) ? cov_sids.collect { |id| id.to_i }.select { |id| id > 0 } : nil
  end

  def coop_cov_extra_param(param_id)
    return 0 unless @coop_cov_params && (@id == Coop::REMOTE_ACTOR_HOST || @id == Coop::REMOTE_ACTOR_CLIENT)
    @coop_cov_params[param_id].to_i
  end

  alias coop_cov_param param
  def param(param_id)
    coop_cov_param(param_id) + coop_cov_extra_param(param_id)
  end

  alias coop_cov_feature_objects feature_objects
  def feature_objects
    objs = coop_cov_feature_objects
    if @coop_cov_spirit_ids && (@id == Coop::REMOTE_ACTOR_HOST || @id == Coop::REMOTE_ACTOR_CLIENT) && defined?(Spirits) && $game_actors
      @coop_cov_spirit_ids.each do |sid|
        sa = $game_actors[Spirits.actor_id(sid)]
        next unless sa && sa != self
        extra = sa.respond_to?(:org_feature_objects) ? sa.org_feature_objects : sa.feature_objects
        objs = objs + extra if extra
      end
    end
    objs
  end

  # При смене экипировки или уровня сразу шлём обновление другу
  alias coop_actor_change_equip change_equip
  def change_equip(slot_id, item)
    coop_actor_change_equip(slot_id, item)
    if Coop::Net.connected? && Coop::State.in_world? && self == Coop::State.local_hero_actor
      Coop::State.send_hero_sync
    end
  end

  alias coop_actor_change_level change_level
  def change_level(level, show)
    coop_actor_change_level(level, show)
    if Coop::Net.connected? && Coop::State.in_world? && self == Coop::State.local_hero_actor
      Coop::State.send_hero_sync
    end
  end
end

if defined?(Spirits::AFNTY) && Spirits::AFNTY[2]
  Spirits::AFNTY[Coop::REMOTE_ACTOR_HOST]   ||= Spirits::AFNTY[2].dup
  Spirits::AFNTY[Coop::REMOTE_ACTOR_CLIENT] ||= Spirits::AFNTY[2].dup
end

class Scene_MenuBase < Scene_Base
  alias coop_menubase_terminate terminate
  def terminate
    coop_menubase_terminate
    is_cov = defined?(Scene_EditPartner) && is_a?(Scene_EditPartner)
    if (is_a?(Scene_Equip) || is_a?(Scene_Menu) || is_cov) && Coop::Net.connected? && Coop::State.in_world?
      Coop::State.send_hero_sync
    end
  end
end

#==============================================================================
# ■ Перехватчики свитчей, переменных, селф-свитчей, ключевых предметов и ковенантов
#==============================================================================
class Game_Switches
  alias coop_sw_set []=
  def []=(switch_id, value)
    old = self[switch_id]
    coop_sw_set(switch_id, value)
    if Coop::Net.connected? && Coop::State.in_world? && !Coop::State.suppress?
      if switch_id == 102 && value == true && old != true
        Coop::State.send_hero_sync
      end
      if !Coop::State.in_intro? && Coop::State.sync_switch?(switch_id) && old != (value == true)
        Coop::Net.send_msg("SW", { "id" => switch_id, "v" => (value == true) })
      elsif !Coop::State.in_intro? && !$game_party.in_battle && !SceneManager.scene_is?(Scene_Battle) &&
            SceneManager.scene_is?(Scene_Map) && $game_map && old != (value == true) &&
            Coop::State::MAP_TMP_SWITCHES[switch_id]
        Coop::Net.send_msg("M5_SW", { "id" => switch_id, "v" => (value == true) })
      end
    end
  end
end

class Game_Variables
  alias coop_vr_set []=
  def []=(variable_id, value)
    old = self[variable_id]
    coop_vr_set(variable_id, value)
    if Coop::Net.connected? && Coop::State.in_world? && !Coop::State.suppress? && !Coop::State.in_intro?
      if Coop::State.sync_variable?(variable_id) && old != value
        Coop::Net.send_msg("VR", { "id" => variable_id, "v" => value })
      elsif variable_id == 31 && value.to_i > 0 && !$game_party.in_battle &&
            $game_map && value.to_i == $game_map.map_id &&
            !(defined?(Coop::Battle) && Coop::Battle.defeat_grace?)
        bx = self[29].to_i
        by = self[30].to_i
        Coop::State.set_shared_bonfire(value.to_i, bx, by)
        Coop::Net.send_msg("BONFIRE", { "m" => value.to_i, "x" => bx, "y" => by })
      end
    end
  end
end

class Game_SelfSwitches
  alias coop_ssw_set []=
  def []=(key, value)
    old = self[key]
    coop_ssw_set(key, value)
    if Coop::Net.connected? && Coop::State.in_world? && !Coop::State.suppress? && !Coop::State.in_intro?
      if Coop::State.sync_self_switch?(key) && old != (value == true)
        Coop::Net.send_msg("SSW", {
          "m" => key[0].to_i,
          "e" => key[1].to_i,
          "c" => key[2].to_s,
          "v" => (value == true)
        })
      end
    end
  end
end

class Game_Party < Game_Unit
  alias coop_party_gain_item gain_item
  def gain_item(item, amount, include_equip = false)
    old_n = item ? item_number(item) : 0
    coop_party_gain_item(item, amount, include_equip)
    if item && Coop::Net.connected? && Coop::State.in_world? && !Coop::State.suppress? && !Coop::State.in_intro?
      if Coop::State.sync_item?(item)
        new_n = item_number(item)
        if new_n != old_n
          Coop::Net.send_msg("KIT", { "id" => item.id, "n" => new_n })
        end
      end
    end
  end

  if method_defined?(:add_spirit)
    alias coop_party_add_spirit add_spirit
    def add_spirit(spirit_id)
      had = include_spirit?(spirit_id)
      coop_party_add_spirit(spirit_id)
      if !had && Coop::Net.connected? && Coop::State.in_world? && !Coop::State.suppress? && !Coop::State.in_intro?
        Coop::Net.send_msg("SPIRIT", { "id" => spirit_id.to_i, "add" => true })
      end
    end
  end

  if method_defined?(:remove_spirit)
    alias coop_party_remove_spirit remove_spirit
    def remove_spirit(spirit_id)
      had = include_spirit?(spirit_id)
      coop_party_remove_spirit(spirit_id)
      if had && Coop::Net.connected? && Coop::State.in_world? && !Coop::State.suppress? && !Coop::State.in_intro?
        Coop::Net.send_msg("SPIRIT", { "id" => spirit_id.to_i, "add" => false })
      end
    end
  end
end
