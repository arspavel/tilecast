-- +goose Up

-- Studio opens the panel's service overlay on the screen itself
-- (show_service_info), so a technician at the screen needs no remote.
ALTER TABLE player_commands DROP CONSTRAINT IF EXISTS player_commands_type_check;
ALTER TABLE player_commands ADD CONSTRAINT player_commands_type_check CHECK (type IN (
    'sync_now','reload_playback','identify_screen','clear_media_cache','clear_website_data',
    'disable_playback','enable_playback','install_player_update','retry_player_recovery',
    'exit_safe_mode','power_assist_sleep','power_assist_wake','retry_current_item',
    'skip_current_item','recreate_renderer','recreate_playback_session','restart_activity',
    'restart_player_process','resynchronize_player','run_player_self_test',
    'install_autostart','remove_autostart',
    'prepare_airplay_session','stop_airplay_session','test_airplay_support',
    'display_power_on','display_power_off','display_set_input','display_set_volume',
    'display_mute','display_unmute','display_set_brightness','display_probe',
    'provision_presentation_network','test_presentation_network',
    'show_service_info'
));

-- +goose Down

DELETE FROM player_commands WHERE type = 'show_service_info';
ALTER TABLE player_commands DROP CONSTRAINT IF EXISTS player_commands_type_check;
ALTER TABLE player_commands ADD CONSTRAINT player_commands_type_check CHECK (type IN (
    'sync_now','reload_playback','identify_screen','clear_media_cache','clear_website_data',
    'disable_playback','enable_playback','install_player_update','retry_player_recovery',
    'exit_safe_mode','power_assist_sleep','power_assist_wake','retry_current_item',
    'skip_current_item','recreate_renderer','recreate_playback_session','restart_activity',
    'restart_player_process','resynchronize_player','run_player_self_test',
    'install_autostart','remove_autostart',
    'prepare_airplay_session','stop_airplay_session','test_airplay_support',
    'display_power_on','display_power_off','display_set_input','display_set_volume',
    'display_mute','display_unmute','display_set_brightness','display_probe',
    'provision_presentation_network','test_presentation_network'
));
