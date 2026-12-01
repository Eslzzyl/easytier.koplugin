local _ = dofile((debug.getinfo(1, "S").source:sub(2):match("^(.*[/\\])") or "./") .. "translation.lua")
return {
    fullname = _("EasyTier"),
    description = _("Manage EasyTier from KOReader."),
}
