package httpapi

import (
	"context"
	"strings"
	"testing"
)

// Every command Studio may send must also pass the database check
// constraint; a type missing from it fails only at insert time, as a 500.
func TestCommandTypesMatchDatabaseConstraint(t *testing.T) {
	withActivityDatabase(t, func(env activityTestEnvironment) {
		var definition string
		if err := env.pool.QueryRow(context.Background(),
			`SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname='player_commands_type_check'`).Scan(&definition); err != nil {
			t.Fatal(err)
		}
		for typ := range commandTypes {
			if !strings.Contains(definition, "'"+typ+"'") {
				t.Errorf("command type %q is allowed by the API but rejected by player_commands_type_check", typ)
			}
		}
	})
}
