// write.cedar: may ossie_draft write the semantic model to this path?
// write_ok: an absolute .yaml or .yml path under the user's home or the temporary folder, with no part of it starting with a
// dot; the database exists; and the file is new (or overwrite was asked for). write() checks the same rules when it writes. See datagraf.steps.draft_plan.
permit (principal == Service::"data-graf", action == Action::"write_model", resource) when { context.write_ok };
