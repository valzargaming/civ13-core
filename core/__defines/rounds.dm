// Round rules (core/modules/rounds/rulesets.dm).

#define ROUND_NOT_STARTED "not started"
#define ROUND_SETTING_UP "setting up"
#define ROUND_RUNNING "running"
#define ROUND_FINISHED "finished"

// Sent by round_rules() when the round starts: (datum/ruleset/ruleset).
#define COMSIG_ROUND_STARTED "round_started"
// Sent by round_rules() when the round finishes: (datum/ruleset/ruleset, reason).
#define COMSIG_ROUND_FINISHED "round_finished"

// round_rules() trait sources: rules the ruleset gives, and rules staff turned on.
#define RULE_SOURCE_RULESET "ruleset"
#define RULE_SOURCE_STAFF "staff"
