local ADDON = ...
local events = CreateFrame("Frame")
local db, char, config, panel, character, hooked
local configRows, displayRows = {}, {}
local requested = {}
local refresh, refreshCounts, renderConfig, attach, addItem, stopDrag, addSet
local dragIndex, dragGrab, dragList
local syncAppearance
local ROW_STEP = 36
local WHITE = "Interface\\Buttons\\WHITE8X8"
local ICON = 134400
local MEDIA = "Interface\\AddOns\\"..ADDON.."\\Media\\"
local getInfo = C_Item and C_Item.GetItemInfo or GetItemInfo
local getCount = C_Item and C_Item.GetItemCount or GetItemCount
local getIcon = C_Item and C_Item.GetItemIconByID or GetItemIcon
local function secret(v) return issecretvalue and issecretvalue(v) end
local function safeNumber(v, default, min, max)
    if secret(v) then return default end
    v = tonumber(v)
    if not v or v ~= v then return default end
    return math.max(min, math.min(max, math.floor(v)))
end
local function trim(s) return (s or ""):match("^%s*(.-)%s*$") end
local function profile() return db.profiles[char.active] or db.profiles[1] end
local function items() return profile().items end
-- Versioned, data-only sharing format. Never evaluate imported text as Lua.
local alphabet="ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local reverse={}; for i=1,#alphabet do reverse[alphabet:sub(i,i)]=i-1 end
local PREFIX="COMPOSED1:"
local PREFIX2="COMPOSED2:"
local MAX_SHARE_ITEMS=1000
local MAX_SHARE_LENGTH=32768
local function encode64(raw)
    local out={}
    for i=1,#raw,3 do
        local a,b,c=raw:byte(i,i+2); local n=a*65536+(b or 0)*256+(c or 0)
        local x=math.floor(n/262144)%64+1; local y=math.floor(n/4096)%64+1
        local z=math.floor(n/64)%64+1; local w=n%64+1
        out[#out+1]=alphabet:sub(x,x)..alphabet:sub(y,y)..(b and alphabet:sub(z,z) or "=")..(c and alphabet:sub(w,w) or "=")
    end
    return table.concat(out)
end
local function decode64(raw)
    if #raw==0 or #raw%4~=0 then return nil end
    local out={}
    for i=1,#raw,4 do
        local a,b,c,d=raw:sub(i,i),raw:sub(i+1,i+1),raw:sub(i+2,i+2),raw:sub(i+3,i+3)
        local x,y,z,w=reverse[a],reverse[b],reverse[c],reverse[d]
        if not x or not y or (not z and c~="=") or (not w and d~="=") then return nil end
        if c=="=" and d~="=" or (c=="=" or d=="=") and i+3~=#raw then return nil end
        local n=x*262144+y*4096+(z or 0)*64+(w or 0)
        out[#out+1]=string.char(math.floor(n/65536)%256)
        if z then out[#out+1]=string.char(math.floor(n/256)%256) end
        if w then out[#out+1]=string.char(n%256) end
    end
    local decoded=table.concat(out)
    if encode64(decoded)~=raw then return nil end
    return decoded
end
local function validName(name)
    return type(name)=="string" and #name>0 and #name<=160 and trim(name)~="" and not name:find("[%c]")
        and select(2,name:gsub("[^\128-\191]",""))<=40
end
local function validPair(id,goal)
    return type(id)=="number" and id>=1 and id<=2147483647 and id==math.floor(id)
        and type(goal)=="number" and goal>=1 and goal<=99999 and goal==math.floor(goal)
end
local function validSet(item)
    if not validName(item.name) or not validPair(item.icon,1) or type(item.members)~="table" or #item.members<1 or #item.members>19 then return false end
    for _,id in ipairs(item.members) do if not validPair(id,1) then return false end end
    return true
end
local function setKey(item)
    local ids={}; for i,id in ipairs(item.members) do ids[i]=id end; table.sort(ids)
    return item.name..":"..table.concat(ids,",")
end
local function exportList(p)
    if not validName(p.name) or #p.items>MAX_SHARE_ITEMS then return nil,"List name or size is not supported for sharing." end
    local prefix=PREFIX
    for _,item in ipairs(p.items) do if item.kind=="set" then prefix=PREFIX2; break end end
    local lines={p.name,tostring(#p.items)}; local seen={}
    for _,item in ipairs(p.items) do
        if item.kind=="set" then
            if not validSet(item) then return nil,"List contains an invalid equipment set." end
            -- Export a portable snapshot, never a character GUID or local set ID.
            lines[#lines+1]="S:"..encode64(item.name)..":"..item.icon..":"..table.concat(item.members,",")
        else
            if not validPair(item.id,item.goal) or seen[item.id] then return nil,"List contains an invalid or duplicate item." end
            seen[item.id]=true; lines[#lines+1]=string.format("%d:%d",item.id,item.goal)
        end
    end
    local encoded=prefix..encode64(table.concat(lines,"\n"))
    if #encoded>MAX_SHARE_LENGTH then return nil,"Export is too long to share." end
    return encoded
end
local function importList(text)
    if #text>MAX_SHARE_LENGTH then return nil,"Import string is too long." end
    text=text:gsub("%s","")
    local prefix=text:sub(1,#PREFIX)
    if prefix~=PREFIX and prefix~=PREFIX2 then return nil,"Invalid or unsupported Composed export." end
    local raw=decode64(text:sub(#prefix+1))
    if not raw then return nil,"Invalid encoded data." end
    local name,n,rest=raw:match("^([^\n]*)\n(%d+)\n?(.*)$"); n=tonumber(n)
    if not validName(name) or not n or n>MAX_SHARE_ITEMS then return nil,"Invalid list name or size." end
    local result={name=name,items={}}; local seen={}
    for line in (rest.."\n"):gmatch("([^\n]*)\n") do
        if #result.items==n then
            if n==0 and rest=="" then break end
            return nil,"Unexpected extra item data."
        end
        if prefix==PREFIX2 and line:sub(1,2)=="S:" then
            local encoded,icon,ids=line:match("^S:([^:]+):(%d+):([%d,]+)$")
            if not encoded then return nil,"Invalid equipment set." end
            local item={kind="set",name=decode64(encoded),icon=tonumber(icon),members={}}
            for id in ids:gmatch("%d+") do item.members[#item.members+1]=tonumber(id) end
            if not validSet(item) then return nil,"Invalid equipment set." end
            result.items[#result.items+1]=item
        else
            local id,goal=line:match("^(%d+):(%d+)$"); id,goal=tonumber(id),tonumber(goal)
            if not validPair(id,goal) or seen[id] then return nil,"Invalid or duplicate item in import." end
            seen[id]=true; result.items[#result.items+1]={id=id,goal=goal}
        end
    end
    if #result.items~=n then return nil,"Incomplete list data." end
    if exportList(result)~=text then return nil,"Invalid list format." end
    return result
end
local function count(id, bagsOnly, includeUses)
    if not getCount then return nil end
    -- Equipment-set callers omit includeUses: they need physical copies.
    local ok, n = pcall(getCount, id, not bagsOnly and db.includeBank, includeUses == true)
    if ok and not secret(n) and type(n) == "number" then return n end
end
local function info(id)
    local name, link, quality, _, _, _, _, _, _, icon
    if getInfo then name, link, quality, _, _, _, _, _, _, icon = getInfo(id) end
    if not name and not requested[id] and C_Item and C_Item.RequestLoadItemDataByID then
        requested[id] = true
        -- Loading is asynchronous; GET_ITEM_INFO_RECEIVED refreshes visible rows.
        pcall(C_Item.RequestLoadItemDataByID, id)
    end
    return name or ("Item #"..id), icon or (getIcon and getIcon(id)) or ICON, link, quality
end
local function ownerID()
    local guid=UnitGUID and UnitGUID("player")
    if not secret(guid) and type(guid)=="string" then return guid end
end
local function getSetID(value)
    local api=C_EquipmentSet
    if not api or secret(value) then return end
    if type(value)=="number" and value>=0 and value==math.floor(value) then return value end
    if type(value)=="string" and api.GetEquipmentSetID then
        local ok,id=pcall(api.GetEquipmentSetID,value)
        if ok and not secret(id) and type(id)=="number" and id>=0 then return id end
    end
end
local function readSet(id)
    local api=C_EquipmentSet
    if not api or not api.GetEquipmentSetInfo or not api.GetItemIDs or id==nil then return end
    local ok,name,icon=pcall(api.GetEquipmentSetInfo,id)
    if not ok or secret(name) or secret(icon) or not validName(name) then return end
    local good,ids=pcall(api.GetItemIDs,id)
    if not good or secret(ids) or type(ids)~="table" then return end
    local ignored={}
    if api.GetIgnoredSlots then
        local success,v=pcall(api.GetIgnoredSlots,id); if success and not secret(v) and type(v)=="table" then ignored=v end
    end
    local item={kind="set",name=name,icon=validPair(icon,1) and icon or ICON,members={},setID=id,owner=ownerID()}
    local slots={}
    for slot=1,19 do
        local v=ids[slot]; local skip=ignored[slot]
        if secret(v) or secret(skip) then return end
        if not skip and validPair(v,1) then item.members[#item.members+1]=v; slots[#slots+1]=slot end
    end
    return item,slots
end
local function isLocalSet(item)
    local owner=ownerID()
    return owner and item.owner==owner and item.setID~=nil
end
local function syncSets(detachDeleted)
    if not db then return end
    for _,p in ipairs(db.profiles) do
        for _,item in ipairs(p.items) do
            if item.kind=="set" and isLocalSet(item) then
                local current=readSet(item.setID)
                if current then
                    item.name=current.name; item.icon=current.icon
                    -- Empty sets are valid locally, but not exportable until they have gear.
                    item.members=current.members
                elseif detachDeleted and C_EquipmentSet and C_EquipmentSet.GetEquipmentSetIDs then
                    local ok,ids=pcall(C_EquipmentSet.GetEquipmentSetIDs)
                    if ok and not secret(ids) and type(ids)=="table" then
                        local exists=false
                        for _,id in pairs(ids) do if not secret(id) and id==item.setID then exists=true; break end end
                        if not exists then item.owner=nil; item.setID=nil end
                    end
                end
            end
        end
    end
end
local function entryInfo(item)
    if item.kind=="set" then return "Set: "..item.name,item.icon or ICON end
    return info(item.id)
end
local function carriedCounts()
    if not C_Container or not C_Container.GetContainerNumSlots or not C_Container.GetContainerItemInfo or not GetInventoryItemID then return end
    local ok,counts=pcall(function()
        local result={}
        for slot=1,19 do
            local id=GetInventoryItemID("player",slot)
            if secret(id) then error("Inventory unavailable") end
            if validPair(id,1) then result[id]=(result[id] or 0)+1 end
        end
        for bag=0,(NUM_BAG_SLOTS or 4) do
            local slots=C_Container.GetContainerNumSlots(bag)
            if secret(slots) then error("Bags unavailable") end
            for slot=1,(slots or 0) do
                local data=C_Container.GetContainerItemInfo(bag,slot)
                if secret(data) then error("Bags unavailable") end
                if data then
                    local id,qty=data.itemID,data.stackCount
                    if secret(id) or secret(qty) then error("Bags unavailable") end
                    if validPair(id,1) then result[id]=(result[id] or 0)+(qty or 1) end
                end
            end
        end
        return result
    end)
    if ok then return counts end
end
local function bankCopies(id)
    if not db.includeBank then return 0 end
    local all,carried=count(id),count(id,true)
    if all==nil or carried==nil then return nil end
    return math.max(0,all-carried)
end
local function setProgress(item)
    -- Prefer exact native locations. The bank flag can be unavailable when
    -- the bank is closed; supplement missing slots with bank-only ID counts.
    local api=C_EquipmentSet
    if isLocalSet(item) and api and api.GetItemLocations and EquipmentManager_UnpackLocation then
        local current,slots=readSet(item.setID)
        if current and #current.members>0 and setKey(current)==setKey(item) then
            local ok,locs=pcall(api.GetItemLocations,item.setID)
            if ok and not secret(locs) and type(locs)=="table" then
                local available,states=0,{}; local complete=true; local bankUsed,missing={},{}
                for i,slot in ipairs(slots) do
                    local loc=locs[slot]
                    if secret(loc) or type(loc)~="number" or loc==0 or loc==1 then complete=false; break end
                    local found=false
                    if loc~=-1 then
                        local good,player,bank,bags,voidStorage=pcall(EquipmentManager_UnpackLocation,loc)
                        if not good or secret(player) or secret(bank) or secret(bags) or secret(voidStorage) then complete=false; break end
                        found=not voidStorage and ((bank and db.includeBank) or (not bank and (player or bags))) and true or false
                        if found and bank then
                            local id=item.members[i]; bankUsed[id]=(bankUsed[id] or 0)+1
                        end
                    elseif db.includeBank then
                        missing[#missing+1]=i
                    end
                    states[i]=found; if found then available=available+1 end
                end
                if complete then
                    local remaining={}
                    for _,i in ipairs(missing) do
                        local id=item.members[i]
                        if remaining[id]==nil then
                            local n=bankCopies(id)
                            if n==nil then return nil,#item.members end
                            remaining[id]=math.max(0,n-(bankUsed[id] or 0))
                        end
                        if remaining[id]>0 then
                            remaining[id]=remaining[id]-1; states[i]=true; available=available+1
                        end
                    end
                    return available,#item.members,states
                end
            end
        end
    end
    -- Portable snapshot: match item IDs, consuming one copy per required slot.
    local inventory=carriedCounts()
    local have,states,available={}, {},0
    for i,id in ipairs(item.members) do
        if have[id]==nil then
            if inventory then
                local bank=bankCopies(id)
                if bank==nil then return nil,#item.members end
                have[id]=(inventory[id] or 0)+bank
            else
                have[id]=count(id)
                if have[id]==nil then return nil,#item.members end
            end
        end
        states[i]=have[id]>0
        if states[i] then available=available+1; have[id]=have[id]-1 end
    end
    return available,#item.members,states
end
local function progress(item)
    if item.kind=="set" then return setProgress(item) end
    -- Charged items use remaining charges; ordinary items use their quantity.
    return count(item.id, false, true),item.goal
end
local function colorCount(n, goal)
    if not n or goal==0 then return .65,.65,.65 end
    if n >= goal then return .35,.85,.47 end
    if n == 0 then return 1,.35,.32 end
    return 1,.72,.3
end
local function background(f, r,g,b,a)
    local t = f:CreateTexture(nil,"BACKGROUND"); t:SetAllPoints(); t:SetColorTexture(r,g,b,a); return t
end
local function label(parent, text, size)
    local f = parent:CreateFontString(nil,"OVERLAY", size == "large" and "GameFontNormalLarge" or size == "small" and "GameFontHighlightSmall" or "GameFontHighlight")
    f:SetText(text or ""); f:SetJustifyH("LEFT"); return f
end
-- Use solid edge textures, not the stretched backdrop edge atlas, for controls.
local controlBorders=setmetatable({}, {__mode="k"})
local function controlPixel(f)
    local factor
    if PixelUtil and PixelUtil.GetPixelToUIUnitFactor then
        factor=PixelUtil.GetPixelToUIUnitFactor()
    elseif GetPhysicalScreenSize then
        local _,h=GetPhysicalScreenSize()
        if h and h>0 then factor=768/h end
    end
    local scale=f:GetEffectiveScale()
    return factor and factor>0 and scale and scale>0 and factor/scale or 1
end
local function sizeControlBorder(f)
    local e=controlBorders[f]; if not e then return end
    local px=controlPixel(f)
    e[1]:SetHeight(px); e[2]:SetHeight(px)
    e[3]:SetWidth(px); e[4]:SetWidth(px)
end
local function controlBorderColor(f,r,g,b,a)
    local e=controlBorders[f]; if not e then return end
    for _,t in ipairs(e) do
        t:SetColorTexture(r,g,b,a or 1)
        if t.SetSnapToPixelGrid then t:SetSnapToPixelGrid(true) end
        if t.SetTexelSnappingBias then t:SetTexelSnappingBias(0) end
    end
end
local function flat(f,r,g,b,a,noBorder)
    f:SetBackdrop({bgFile=WHITE})
    f:SetBackdropColor(r or .095,g or .095,b or .095,a or 1)
    if noBorder then return end
    local top=f:CreateTexture(nil,"BORDER"); top:SetPoint("TOPLEFT"); top:SetPoint("TOPRIGHT")
    local bottom=f:CreateTexture(nil,"BORDER"); bottom:SetPoint("BOTTOMLEFT"); bottom:SetPoint("BOTTOMRIGHT")
    local left=f:CreateTexture(nil,"BORDER"); left:SetPoint("TOPLEFT"); left:SetPoint("BOTTOMLEFT")
    local right=f:CreateTexture(nil,"BORDER"); right:SetPoint("TOPRIGHT"); right:SetPoint("BOTTOMRIGHT")
    controlBorders[f]={top,bottom,left,right}
    sizeControlBorder(f); controlBorderColor(f,.28,.28,.28,1)
    f:HookScript("OnShow",sizeControlBorder)
end
local function button(parent, text, w, h, fn, style)
    local b=CreateFrame("Button",nil,parent,"BackdropTemplate"); b:SetSize(w,h)
    local normal={.105,.105,.105}; local hover={.18,.18,.18}
    if style=="choice" then normal={.075,.075,.075}; hover={.16,.16,.16} end
    flat(b,normal[1],normal[2],normal[3],1,style=="choice" or style=="tab")
    if style=="tab" then
        -- Three-sided tab: the strip below supplies the inactive bottom edge.
        local top=b:CreateTexture(nil,"ARTWORK"); top:SetPoint("TOPLEFT"); top:SetPoint("TOPRIGHT"); top:SetHeight(1)
        local left=b:CreateTexture(nil,"ARTWORK"); left:SetPoint("TOPLEFT"); left:SetPoint("BOTTOMLEFT"); left:SetWidth(1)
        local right=b:CreateTexture(nil,"ARTWORK"); right:SetPoint("TOPRIGHT"); right:SetPoint("BOTTOMRIGHT"); right:SetWidth(1)
        b.tabEdges={top,left,right}
        for _,edge in ipairs(b.tabEdges) do edge:SetColorTexture(.28,.28,.28,1) end
    end
    local leftAligned=style=="choice" or style=="dropdown"
    local t=label(b,text); t:SetPoint("LEFT",leftAligned and 10 or 4,0); t:SetPoint("RIGHT",style=="dropdown" and -25 or -4,0)
    t:SetJustifyH(leftAligned and "LEFT" or "CENTER"); t:SetWordWrap(false); t:SetTextColor(.85,.85,.85)
    b.textLabel=t
    b.SetText=function(self,value) self.textLabel:SetText(value) end
    b.GetText=function(self) return self.textLabel:GetText() end
    local function paint(self,over)
        local c=over and hover or normal
        if self.selected then c={.19,.19,.19} end
        self:SetBackdropColor(c[1],c[2],c[3],style=="tab" and not self.selected and 0 or 1)
        if style=="tab" then
            local edge=over and not self.selected and .55 or .28
            for _,texture in ipairs(self.tabEdges) do texture:SetColorTexture(edge,edge,edge,1) end
        elseif style~="choice" then
            local edge=over and .55 or .28
            controlBorderColor(self,edge,edge,edge,1)
        end
        if style=="tab" and self.selected then
            self.textLabel:SetTextColor(colorCount(1,2))
        else
            self.textLabel:SetTextColor(self.selected and 1 or .85,self.selected and .87 or .85,self.selected and .58 or .85)
        end
    end
    b.Paint=paint
    b:SetScript("OnEnter",function(self) paint(self,true) end)
    b:SetScript("OnLeave",function(self) paint(self,false) end)
    b:SetScript("OnMouseDown",function(self) if style~="tab" then self:SetBackdropColor(.065,.065,.065,1) end end)
    b:SetScript("OnMouseUp",function(self) paint(self,self:IsMouseOver()) end)
    b:SetScript("OnClick",fn)
    return b
end
local function iconButton(parent,w,h,fn,texture,size)
    local b=button(parent,"",w,h,fn)
    local icon=b:CreateTexture(nil,"ARTWORK"); icon:SetSize(size,size)
    icon:SetPoint("CENTER"); icon:SetTexture(MEDIA..texture..".tga")
    b.icon=icon
    return b
end
local function closeButton(parent,w,h,fn,size)
    local b=iconButton(parent,w,h,fn,"times",size or 20)
    b.closeIcon=b.icon
    return b
end
local function edit(parent, w, h)
    local e=CreateFrame("EditBox",nil,parent,"BackdropTemplate"); e:SetSize(w,h); e:SetAutoFocus(false)
    flat(e,.055,.055,.055); e:SetFontObject(GameFontHighlight); e:SetTextInsets(6,6,0,0)
    e:SetScript("OnEscapePressed",function(self) self:ClearFocus() end)
    return e
end
local function check(parent,text,w,fn)
    local b=CreateFrame("Button",nil,parent); b:SetSize(w,24)
    local square=CreateFrame("Frame",nil,b,"BackdropTemplate"); square:SetSize(15,15); square:SetPoint("LEFT"); flat(square,.07,.07,.07)
    local mark=square:CreateTexture(nil,"ARTWORK"); mark:SetPoint("TOPLEFT",3,-3); mark:SetPoint("BOTTOMRIGHT",-3,3); mark:SetColorTexture(.75,.75,.75,1); mark:Hide()
    local t=label(b,text,"small"); t:SetPoint("LEFT",square,"RIGHT",7,0)
    b.SetChecked=function(self,v) self.checked=not not v; mark:SetShown(self.checked) end
    b.GetChecked=function(self) return self.checked==true end
    b:SetScript("OnClick",function(self) self:SetChecked(not self:GetChecked()); fn(self:GetChecked()) end)
    return b
end
local function flatSlider(parent,w,h,vertical)
    local sl=CreateFrame("Slider",nil,parent,"BackdropTemplate"); sl:SetSize(w,h)
    if vertical then
        -- Scroll tracks have a flat background without an outline.
        sl:SetBackdrop({bgFile=WHITE}); sl:SetBackdropColor(.075,.075,.075,1)
    else
        flat(sl,.075,.075,.075)
    end
    sl:SetOrientation(vertical and "VERTICAL" or "HORIZONTAL")
    local thumb=sl:CreateTexture(nil,"ARTWORK"); thumb:SetColorTexture(.42,.42,.42,1); thumb:SetSize(vertical and w-4 or 10,vertical and 24 or h-4); sl:SetThumbTexture(thumb)
    sl:EnableMouse(true); return sl
end
local function flatScroll(parent,w,h)
    local sf=CreateFrame("ScrollFrame",nil,parent); sf:SetSize(w,h); sf:EnableMouseWheel(true)
    local bar=flatSlider(parent,10,h,true); bar:SetPoint("TOPLEFT",sf,"TOPRIGHT",8,0); bar:SetMinMaxValues(0,1); bar:SetValue(0)
    bar:SetScript("OnValueChanged",function(_,v) if not sf.syncing then sf:SetVerticalScroll(v) end end)
    sf:SetScript("OnVerticalScroll",function(self,v) self.syncing=true; bar:SetValue(v); self.syncing=false end)
    sf:SetScript("OnScrollRangeChanged",function(self,_,v)
        self.syncing=true; bar:SetMinMaxValues(0,math.max(1,v)); bar:SetValue(math.min(self:GetVerticalScroll(),v)); bar:SetShown(v>0); self.syncing=false
        if self:GetVerticalScroll()>v then self:SetVerticalScroll(v) end
    end)
    sf:SetScript("OnMouseWheel",function(self,d) self:SetVerticalScroll(math.max(0,math.min(self:GetVerticalScrollRange(),self:GetVerticalScroll()-d*ROW_STEP*2))) end)
    bar:Hide(); sf.bar=bar; return sf
end
local function tooltip(f,item)
    if not item then return end
    GameTooltip:SetOwner(f,"ANCHOR_RIGHT")
    if item.kind=="set" then
        local n,total,states=setProgress(item)
        GameTooltip:SetText("Set: "..item.name)
        GameTooltip:AddLine("Equipment set - "..(n and tostring(n) or "?").."/"..total.." available",.8,.8,.8)
        for i,id in ipairs(item.members) do
            local name=info(id); local r,g,b=.65,.65,.65
            if states then r,g,b=colorCount(states[i] and 1 or 0,1) end
            GameTooltip:AddLine(name,r,g,b)
        end
        if not isLocalSet(item) then GameTooltip:AddLine("Shared set: matched by item ID.",.65,.65,.65) end
    else GameTooltip:SetHyperlink("item:"..item.id) end
    GameTooltip:Show()
end
local function cursorEntry()
    local kind,id,link=GetCursorInfo()
    if secret(kind) or secret(id) or secret(link) then return end
    if kind=="equipmentset" then
        local setID=getSetID(id) or getSetID(link)
        if setID~=nil then return "set",setID end
    elseif kind=="item" then
        id=tonumber(id) or (type(link)=="string" and tonumber(link:match("item:(%d+)")))
        if validPair(id,1) then return "item",id end
    end
end
local function duplicateSet(item,id,snapshot)
    if item.kind~="set" then return false end
    if isLocalSet(item) then return item.setID==id end
    return snapshot and setKey(item)==setKey(snapshot) or false
end
local function canDrop(f)
    return db and f and f:IsShown() and f.listPage:IsShown() and not f.menu:IsShown()
        and not f.prompt:IsShown() and not f.deletePrompt:IsShown() and not f.exportPrompt:IsShown()
end
local function dropFeedback(f)
    local kind,id
    if canDrop(f) and not dragIndex and f:IsMouseOver() then kind,id=cursorEntry() end
    local state
    if id~=nil then
        local snapshot=kind=="set" and readSet(id)
        if kind~="set" or (snapshot and #snapshot.members>0) then
            state="new"
            for _,item in ipairs(items()) do
                if (kind=="item" and item.kind~="set" and item.id==id) or (kind=="set" and duplicateSet(item,id,snapshot)) then state="duplicate"; break end
            end
        end
    end
    if state==f.dropState then return end
    f.dropState=state
    if state then
        local r,g,b=colorCount(state=="new" and 2 or 1,2)
        f.dropBorder:SetBackdropBorderColor(r,g,b,1)
    end
    f.dropBorder:SetShown(state~=nil)
end
local function receive()
    if not canDrop(config) then return end
    local kind,id=cursorEntry()
    if kind=="item" then addItem(id); ClearCursor()
    elseif kind=="set" and addSet(id) then ClearCursor() end
    dropFeedback(config)
end
local function enableDrop(f)
    f:EnableMouse(true); f:SetScript("OnReceiveDrag",receive)
end
local function commit(e)
    local item = e.item
    if not item or item.kind=="set" then return end
    local n = safeNumber(e:GetText(),item.goal,1,99999)
    item.goal = n; e:SetText(tostring(n)); refreshCounts()
end
local function makeRow(parent, index)
    local r = CreateFrame("Frame",nil,parent); r:SetHeight(34); enableDrop(r)
    r.bg = background(r,.115,.115,.115,.95)
    r.dragBorder=CreateFrame("Frame",nil,r,"BackdropTemplate"); r.dragBorder:SetAllPoints(); r.dragBorder:SetBackdrop({edgeFile=WHITE,edgeSize=1}); r.dragBorder:SetBackdropBorderColor(.95,.75,.38,1); r.dragBorder:EnableMouse(false); r.dragBorder:Hide()
    r.handle = CreateFrame("Button",nil,r); r.handle:SetSize(28,32); r.handle:SetPoint("LEFT",2,0)
    r.handle:RegisterForDrag("LeftButton")
    local grip = r.handle:CreateTexture(nil,"ARTWORK"); grip:SetSize(16,16); grip:SetPoint("CENTER"); grip:SetTexture(MEDIA.."grip.tga"); r.handle.grip=grip
    r.handle:SetScript("OnDragStart",function()
        if not r.item then return end
        if config.activeEdit then config.activeEdit:ClearFocus() end
        dragIndex=r.index; dragList=items()
        local _,cy=GetCursorPosition(); local scale=config.scroll:GetEffectiveScale()
        dragGrab=math.max(0,math.min(34,config.scroll:GetTop()-cy/scale+config.scroll:GetVerticalScroll()-(r.index-1)*ROW_STEP))
        r.bg:SetColorTexture(.25,.25,.25,1); r.dragBorder:Show(); GameTooltip:Hide()
    end)
    r.handle:SetScript("OnDragStop",function() if stopDrag then stopDrag() end end)
    r.handle:SetScript("OnEnter",function(self) if dragIndex then return end; GameTooltip:SetOwner(self,"ANCHOR_RIGHT"); GameTooltip:SetText("Drag to reorder"); GameTooltip:Show() end)
    r.handle:SetScript("OnLeave",function() GameTooltip:Hide() end)
    r.handle:SetScript("OnReceiveDrag",receive)
    r.iconButton = CreateFrame("Button",nil,r); r.iconButton:SetSize(26,26); r.iconButton:SetPoint("LEFT",r.handle,"RIGHT",3,0)
    r.icon = r.iconButton:CreateTexture(nil,"ARTWORK"); r.icon:SetAllPoints(); r.icon:SetTexCoord(.07,.93,.07,.93)
    r.iconButton:SetScript("OnEnter",function(self) if r.item then tooltip(self,r.item) end end)
    r.iconButton:SetScript("OnLeave",function() GameTooltip:Hide() end)
    r.iconButton:SetScript("OnReceiveDrag",receive)
    r.name = label(r,""); r.name:SetPoint("LEFT",r.iconButton,"RIGHT",8,0); r.name:SetWidth(245); r.name:SetWordWrap(false)
    r.have = label(r,""); r.have:SetWidth(56); r.have:SetJustifyH("CENTER")
    r.goal = edit(r,60,24); r.goal:SetNumeric(true); r.goal:SetMaxLetters(5); enableDrop(r.goal)
    r.goal:SetScript("OnEditFocusGained",function(self) config.activeEdit=self; self:HighlightText() end)
    r.goal:SetScript("OnEditFocusLost",function(self) if config.activeEdit == self then config.activeEdit=nil end; commit(self) end)
    r.goal:SetScript("OnEnterPressed",function(self) self:ClearFocus() end)
    r.setGoal=label(r,"","small"); r.setGoal:SetWidth(60); r.setGoal:SetJustifyH("CENTER"); r.setGoal:Hide()
    r.remove = closeButton(r,24,24,function()
        if dragIndex then stopDrag() end
        if config.activeEdit then config.activeEdit:ClearFocus() end
        table.remove(items(),r.index); refresh()
    end,14); r.remove:SetPoint("RIGHT",-7,0); r.remove:SetScript("OnReceiveDrag",receive)
    r.remove:SetScript("OnEnter",function(self)
        self:SetBackdropColor(.105,.105,.105,1)
        controlBorderColor(self,1,.35,.32,1)
    end)
    r.remove:SetScript("OnLeave",function(self)
        self:SetBackdropColor(.105,.105,.105,1)
        controlBorderColor(self,.28,.28,.28,1)
    end)
    r.remove:SetScript("OnMouseDown",function(self)
        self:SetBackdropColor(.105,.105,.105,1)
    end)
    r.remove:SetScript("OnMouseUp",function(self)
        self:SetBackdropColor(.105,.105,.105,1)
        if self:IsMouseOver() then
            controlBorderColor(self,1,.35,.32,1)
        else
            controlBorderColor(self,.28,.28,.28,1)
        end
    end)
    r.goal:SetPoint("RIGHT",r.remove,"LEFT",-6,0)
    r.setGoal:SetPoint("CENTER",r.goal,"CENTER",0,0)
    r.have:SetPoint("RIGHT",r.goal,"LEFT",-16,0)
    r.index=index; return r
end
-- Auction searching: prefer the public Auctionator integration when present,
-- otherwise drive the built-in Browse/Buy UI. No automated purchases or scans.
local function auctionOpen()
    return (AuctionFrame and AuctionFrame:IsVisible()) or
        (AuctionHouseFrame and AuctionHouseFrame:IsVisible())
end
local function searchAuction(item)
    if not item or item.kind=="set" or not auctionOpen() then return end
    local name=getInfo and getInfo(item.id)
    if secret(name) or type(name)~="string" or name=="" then
        info(item.id); print("Composed: Item data is still loading. Click again in a moment."); return
    end
    local query=name
    local api=Auctionator and Auctionator.API and Auctionator.API.v1
    -- Auctionator's exact-search API adds its own exact-match encoding.
    -- Passing literal quotes to MultiSearch can break the search.
    if api and type(api.MultiSearchExact)=="function" then
        local ok,result=pcall(api.MultiSearchExact,"Composed",{name})
        if ok and result~=false then return end
    end
    -- Keep older Auctionator versions functional if exact search is unavailable.
    if api and type(api.MultiSearch)=="function" then
        local ok,result=pcall(api.MultiSearch,"Composed",{name})
        if ok and result~=false then return end
    end
    if AuctionFrame and AuctionFrame:IsVisible() and BrowseName then
        if AuctionFrameTab1 then AuctionFrameTab1:Click() end
        if BrowseResetButton then BrowseResetButton:Click() end
        BrowseName:SetText(query); BrowseName:ClearFocus()
        if BrowseSearchButton and BrowseSearchButton:IsEnabled() then
            BrowseSearchButton:Click(); return
        end
        print("Composed: Search is ready in Browse. Click Search when it becomes available.")
        return
    end
    local ah=AuctionHouseFrame
    if ah and ah:IsVisible() and ah.SearchBar then
        if ah.BuyTab then ah.BuyTab:Click()
        elseif ah.SetDisplayMode and AuctionHouseFrameDisplayMode then ah:SetDisplayMode(AuctionHouseFrameDisplayMode.Buy) end
        local bar=ah.SearchBar
        if bar.SetSearchText then
            bar:SetSearchText(query)
            if bar.SearchButton then
                if bar.SearchButton:IsEnabled() then bar.SearchButton:Click(); return end
            elseif bar.Search then bar:Search(); return
            elseif ah.SendBrowseQuery then ah:SendBrowseQuery(query,nil,nil,{}); return end
            print("Composed: Search is ready in Buy. Click Search to continue."); return
        end
    end
    print("Composed: This auction house interface is not supported yet.")
end
local function makeDisplayRow()
    local r=CreateFrame("Button",nil,panel); r:SetSize(206,25)
    r.icon=r:CreateTexture(nil,"ARTWORK"); r.icon:SetSize(23,23); r.icon:SetPoint("LEFT",0,0); r.icon:SetTexCoord(.07,.93,.07,.93)
    r.name=label(r,"","small"); r.name:SetPoint("LEFT",r.icon,"RIGHT",5,0); r.name:SetWidth(119); r.name:SetWordWrap(false)
    r.count=label(r,"","small"); r.count:SetPoint("RIGHT",-3,0); r.count:SetWidth(56); r.count:SetJustifyH("RIGHT")
    r.hover=r:CreateTexture(nil,"BACKGROUND"); r.hover:SetAllPoints(); r.hover:SetColorTexture(1,1,1,.065); r.hover:Hide()
    r:RegisterForClicks("LeftButtonUp")
    r:SetScript("OnClick",function(self) searchAuction(self.item) end)
    r:SetScript("OnEnter",function(self)
        if not self.item then return end
        tooltip(self,self.item)
        if self.item.kind~="set" and auctionOpen() then
            self.hover:Show(); GameTooltip:AddLine("Click to search the Auction House",.72,.82,1); GameTooltip:Show()
        end
    end)
    r:SetScript("OnLeave",function(self) self.hover:Hide(); GameTooltip:Hide() end)
    r:SetScript("OnHide",function(self) self.hover:Hide() end)
    return r
end
local appearanceDefaults={background={.045,.045,.045},border={.26,.26,.26},backgroundAlpha=.93,borderAlpha=1,autoWrap=true,iconSize=20,iconZoom=10,fontSize=12}
local function panelCapacity(rowHeight)
    if db.autoWrap and character then
        local h=character:GetHeight()*character:GetEffectiveScale()/panel:GetEffectiveScale()
        if h>0 then return math.max(1,math.floor((h-38)/rowHeight)) end
    end
    return db.rowsPerColumn
end
local function updateDisplay()
    if not panel then return end
    local list=items(); local rowHeight=math.max(db.iconSize+4,db.fontSize+6)
    local per=panelCapacity(rowHeight); local cols=math.max(1,math.ceil(#list/per)); local rows=math.min(#list,per)
    local colWidth=math.max(212,db.iconSize+db.fontSize*13+44)
    panel:SetSize(cols*colWidth+12,math.max(57,rows*rowHeight+38))
    panel:SetBackdropColor(db.background[1],db.background[2],db.background[3],db.backgroundAlpha)
    panel:SetBackdropBorderColor(db.border[1],db.border[2],db.border[3],db.borderAlpha)
    panel.title:SetText(profile().name); panel.empty:SetShown(#list==0)
    local zoom=db.iconZoom/100
    for i,item in ipairs(list) do
        local r=displayRows[i] or makeDisplayRow(); displayRows[i]=r
        if r.item~=item then r.hover:Hide() end
        r.item=item; r:ClearAllPoints(); r:SetPoint("TOPLEFT",panel,"TOPLEFT",8+math.floor((i-1)/per)*colWidth,-32-((i-1)%per)*rowHeight)
        r:SetSize(colWidth-6,rowHeight); r.icon:SetSize(db.iconSize,db.iconSize); r.icon:SetTexCoord(zoom,1-zoom,zoom,1-zoom)
        local countWidth=math.max(56,db.fontSize*6)
        r.count:SetWidth(countWidth); r.name:SetWidth(math.max(30,colWidth-6-db.iconSize-countWidth-13))
        local font,_,flags=r.name:GetFont(); if font then r.name:SetFont(font,db.fontSize,flags) end
        font,_,flags=r.count:GetFont(); if font then r.count:SetFont(font,db.fontSize,flags) end
        local name,icon=entryInfo(item); r.name:SetText(name); r.icon:SetTexture(icon); r:Show()
    end
    for i=#list+1,#displayRows do displayRows[i]:Hide(); displayRows[i].item=nil end
end
refreshCounts=function()
    if not db then return end
    local list=items(); local ready=0
    for i,item in ipairs(list) do
        local n,goal=progress(item); if n and goal>0 and n>=goal then ready=ready+1 end
        local r=displayRows[i]
        if r and r.item==item then
            r.count:SetText((n and tostring(n) or "?").."/"..goal); r.count:SetTextColor(colorCount(n,goal)); r.name:SetTextColor(colorCount(n,goal))
        end
        r=configRows[i]
        if r and r.item==item then
            r.have:SetText(n and tostring(n) or "?"); r.have:SetTextColor(colorCount(n,goal)); r.name:SetTextColor(colorCount(n,goal))
            if item.kind=="set" then r.setGoal:SetText(tostring(goal)) end
        end
    end
    if panel then panel.status:SetText(ready.."/"..#list.." ready") end
    if config then config.status:SetText(ready.." of "..#list.." items ready") end
end
renderConfig=function()
    if not config then return end
    local list=items()
    config.profileButton:SetText(profile().name)
    config.bank:SetChecked(db.includeBank)
    config.child:SetHeight(math.max(1,#list*36)); config.empty:SetShown(#list==0)
    for i,item in ipairs(list) do
        local r=configRows[i] or makeRow(config.child,i); configRows[i]=r
        r.item=item; r.goal.item=item.kind~="set" and item or nil; r.index=i; r:SetWidth(548); r:ClearAllPoints(); r:SetPoint("TOPLEFT",0,-(i-1)*36)
        local dragging=dragList==list and dragIndex==i
        if dragging then r.bg:SetColorTexture(.25,.25,.25,1) else r.bg:SetColorTexture(.115,.115,.115,.95) end
        r.dragBorder:SetShown(dragging)
        local name,icon=entryInfo(item); r.name:SetText(name); r.icon:SetTexture(icon)
        r.goal:SetShown(item.kind~="set"); r.setGoal:SetShown(item.kind=="set")
        if item.kind=="set" then r.setGoal:SetText(tostring(#item.members))
        elseif not r.goal:HasFocus() then r.goal:SetText(tostring(item.goal)) end
        r:Show()
    end
    for i=#list+1,#configRows do
        local r=configRows[i]; r.item=nil; r.goal.item=nil; r:Hide()
    end
    config.scroll:SetVerticalScroll(math.min(config.scroll:GetVerticalScroll(),math.max(0,#list*36-config.scroll:GetHeight())))
end
refresh=function()
    updateDisplay(); renderConfig(); refreshCounts()
end
addItem=function(id)
    if dragIndex then stopDrag() end
    if config and config.activeEdit then config.activeEdit:ClearFocus() end
    local list=items()
    for i,item in ipairs(list) do
        if item.id==id then
            if config then config.scroll:SetVerticalScroll(math.min((i-1)*36,math.max(0,#list*36-config.scroll:GetHeight()))); if configRows[i] then configRows[i].goal:SetFocus() end end
            return
        end
    end
    list[#list+1]={id=id,goal=1}; refresh()
    if config then config.scroll:SetVerticalScroll(math.max(0,#list*36-config.scroll:GetHeight())); if configRows[#list] then configRows[#list].goal:SetFocus() end end
end
addSet=function(id)
    local snapshot=readSet(id)
    if not snapshot or #snapshot.members==0 then print("Composed: This equipment set has no trackable items or is unavailable."); return false end
    if dragIndex then stopDrag() end
    if config and config.activeEdit then config.activeEdit:ClearFocus() end
    local list=items()
    for i,item in ipairs(list) do
        if duplicateSet(item,id,snapshot) then
            if config then config.scroll:SetVerticalScroll(math.min((i-1)*36,math.max(0,#list*36-config.scroll:GetHeight()))) end
            return true
        end
    end
    list[#list+1]=snapshot; refresh()
    if config then config.scroll:SetVerticalScroll(math.max(0,#list*36-config.scroll:GetHeight())) end
    return true
end
local function selectProfile(i)
    if dragIndex then stopDrag() end
    if config.activeEdit then config.activeEdit:ClearFocus() end
    char.active=i; char.activeID=db.profiles[i].id; config.menu:Hide(); config.scroll:SetVerticalScroll(0); refresh()
end
local function closePrompt(p)
    p.input:ClearFocus(); p.importBox:ClearFocus(); p:Hide()
end
local function prompt(mode)
    local p=config.prompt; config.deletePrompt:Hide(); config.exportPrompt.input:ClearFocus(); config.exportPrompt:Hide(); p.mode=mode; p.importBox:SetText(""); p.imported=nil
    p.importStatus:SetText("Paste a Composed export to populate this list."); p.importStatus:SetTextColor(.65,.65,.65)
    p.title:SetText(mode=="new" and "New / Import list" or "Rename list")
    p:SetHeight(mode=="new" and 218 or 142)
    p.importLabel:SetShown(mode=="new"); p.importBox:SetShown(mode=="new"); p.importStatus:SetShown(mode=="new")
    p.save:SetText(mode=="new" and "Create" or "Save")
    p.input:SetText(mode=="new" and "" or profile().name); p:Show(); p.input:SetFocus(); p.input:HighlightText()
end
local function savePrompt()
    local p=config.prompt; local name=trim(p.input:GetText())
    if p.mode=="new" and trim(p.importBox:GetText())~="" and not p.imported then return end
    if not validName(name) then
        if p.mode=="new" then p.importStatus:SetText("Enter a list name (1-40 characters)."); p.importStatus:SetTextColor(1,.45,.35) end
        p.input:SetFocus(); return
    end
    if p.mode=="new" then
        db.nextID=db.nextID+1; db.profiles[#db.profiles+1]={id=db.nextID,name=name,items=p.imported and p.imported.items or {}}; selectProfile(#db.profiles)
    else profile().name=name; refresh() end
    closePrompt(p)
end
local function appearanceChanged()
    updateDisplay(); refreshCounts()
end
local function pickColor(key,swatch)
    local rgb=db[key]; local old={rgb[1],rgb[2],rgb[3]}
    local function apply(r,g,b)
        db[key]={r,g,b}; swatch:SetColorTexture(r,g,b,1); appearanceChanged()
    end
    local picker=ColorPickerFrame
    if picker and picker.SetupColorPickerAndShow then
        picker:SetupColorPickerAndShow({r=rgb[1],g=rgb[2],b=rgb[3],hasOpacity=false,
            swatchFunc=function() apply(picker:GetColorRGB()) end,
            cancelFunc=function() apply(old[1],old[2],old[3]) end})
    elseif picker and picker.SetColorRGB then
        picker:Hide(); picker.func=nil; picker.swatchFunc=nil; picker.opacityFunc=nil; picker.hasOpacity=false
        picker:SetColorRGB(rgb[1],rgb[2],rgb[3]); picker.func=function() apply(picker:GetColorRGB()) end; picker.swatchFunc=picker.func
        picker.cancelFunc=function() apply(old[1],old[2],old[3]) end; picker:Show()
    else print("Composed: Color picker is not available.") end
end
local function createAppearance(f,page)
    local controls={}; local busy=false
    local function heading(text,y)
        local l=label(page,text); l:SetPoint("TOPLEFT",18,y); l:SetTextColor(.82,.82,.82)
        local line=page:CreateTexture(nil,"ARTWORK"); line:SetColorTexture(.22,.22,.22,1); line:SetPoint("TOPLEFT",18,y-20); line:SetSize(564,1)
    end
    local function slider(key,text,y,min,max,step,percent)
        local l=label(page,text,"small"); l:SetPoint("TOPLEFT",20,y-3)
        local sl=flatSlider(page,210,14,false); sl:SetPoint("TOPLEFT",220,y); sl:SetMinMaxValues(min,max); sl:SetValueStep(step); sl:SetObeyStepOnDrag(true)
        local v=label(page,"","small"); v:SetPoint("LEFT",sl,"RIGHT",10,0); v:SetWidth(80)
        local function show(n) v:SetText(percent and (math.floor(n*100+.5).."%") or (math.floor(n+.5)..(key=="iconZoom" and "%" or ""))) end
        sl:SetScript("OnValueChanged",function(_,n) show(n); if not busy then db[key]=n; appearanceChanged() end end)
        controls[key]=function() sl:SetValue(db[key]); show(db[key]) end
        return sl,l,v
    end
    local function swatch(key,text,y)
        local l=label(page,text,"small"); l:SetPoint("TOPLEFT",20,y-4)
        local chip=button(page,"",50,22,function() end); chip:SetPoint("TOPLEFT",220,y)
        local fill=chip:CreateTexture(nil,"ARTWORK"); fill:SetPoint("TOPLEFT",3,-3); fill:SetPoint("BOTTOMRIGHT",-3,3)
        chip:SetScript("OnClick",function() pickColor(key,fill) end)
        controls[key]=function() local c=db[key]; fill:SetColorTexture(c[1],c[2],c[3],1) end
    end
    heading("Character pane checklist",-8)
    swatch("background","Background color",-38); slider("backgroundAlpha","Background opacity",-70,0,1,.01,true)
    swatch("border","Border color",-98); slider("borderAlpha","Border opacity",-130,0,1,.01,true)
    heading("Layout",-161)
    local auto=check(page,"Auto wrap to character pane height",300,function(v) db.autoWrap=v; syncAppearance(); appearanceChanged() end); auto:SetPoint("TOPLEFT",20,-191)
    local rowsLabel=label(page,"Rows per column","small"); rowsLabel:SetPoint("TOPLEFT",20,-228)
    f.rowsBox=edit(page,54,24); f.rowsBox:SetPoint("TOPLEFT",220,-222); f.rowsBox:SetNumeric(true); f.rowsBox:SetMaxLetters(2)
    local function saveRows(self) db.rowsPerColumn=safeNumber(self:GetText(),db.rowsPerColumn,1,50); self:SetText(tostring(db.rowsPerColumn)); appearanceChanged() end
    f.rowsBox:SetScript("OnEditFocusLost",saveRows); f.rowsBox:SetScript("OnEnterPressed",function(self) self:ClearFocus() end)
    local hint=label(page,"Used when auto wrap is off.","small"); hint:SetPoint("LEFT",f.rowsBox,"RIGHT",10,0); hint:SetTextColor(.56,.56,.56)
    heading("Items",-260)
    slider("iconSize","Icon size",-294,12,48,1); slider("iconZoom","Icon zoom (crop per edge)",-326,0,25,1); slider("fontSize","Item font size",-358,8,24,1)
    local reset=button(page,"Reset appearance",132,26,function()
        f.rowsBox:ClearFocus(); for k,v in pairs(appearanceDefaults) do db[k]=type(v)=="table" and {v[1],v[2],v[3]} or v end
        db.rowsPerColumn=12; syncAppearance(); appearanceChanged()
    end); reset:SetPoint("TOPLEFT",18,-390)
    heading("List dropdown",-423)
    local sortAdded=check(page,"Sort list names by order added (instead of A-Z)",400,function(v) db.sortListsByAdded=v end)
    sortAdded:SetPoint("TOPLEFT",20,-448)
    syncAppearance=function()
        busy=true; for _,fn in pairs(controls) do fn() end
        sortAdded:SetChecked(db.sortListsByAdded)
        auto:SetChecked(db.autoWrap); f.rowsBox:SetText(tostring(db.rowsPerColumn)); f.rowsBox:EnableMouse(not db.autoWrap); if db.autoWrap then f.rowsBox:ClearFocus() end
        f.rowsBox:SetAlpha(db.autoWrap and .4 or 1); rowsLabel:SetAlpha(db.autoWrap and .4 or 1); busy=false
    end
    syncAppearance()
end
local function createConfig()
    if config then return end
    config=CreateFrame("Frame","ComposedConfig",UIParent,"BackdropTemplate"); local f=config
    f:SetSize(600,586); f:SetPoint("CENTER",UIParent,"CENTER",145,0); f:SetFrameStrata("DIALOG"); f:SetClampedToScreen(true)
    f:SetBackdrop({bgFile=WHITE,edgeFile=WHITE,edgeSize=1}); f:SetBackdropColor(.06,.06,.06,.98); f:SetBackdropBorderColor(.28,.28,.28,1)
    f:SetMovable(true); enableDrop(f)
    f.dropBorder=CreateFrame("Frame",nil,f,"BackdropTemplate"); f.dropBorder:SetAllPoints(); f.dropBorder:SetFrameLevel(f:GetFrameLevel()+35)
    f.dropBorder:SetBackdrop({edgeFile=WHITE,edgeSize=2}); f.dropBorder:EnableMouse(false); f.dropBorder:Hide()
    local titlebar=CreateFrame("Frame",nil,f); titlebar:SetPoint("TOPLEFT",0,0); titlebar:SetPoint("TOPRIGHT",0,0); titlebar:SetHeight(34); titlebar:EnableMouse(true); titlebar:RegisterForDrag("LeftButton")
    titlebar:SetScript("OnDragStart",function() f:StartMoving() end); titlebar:SetScript("OnDragStop",function() f:StopMovingOrSizing() end); titlebar:SetScript("OnReceiveDrag",receive)
    local title=label(titlebar,"Composed", "large"); title:SetPoint("LEFT",15,-2); title:SetTextColor(colorCount(1,1))
    local separator=label(titlebar,"||", "large"); separator:SetPoint("LEFT",title,"RIGHT",5,0); separator:SetTextColor(.5,.5,.5)
    local subtitle=label(titlebar,"Item & Set Inventory Manager", "large"); subtitle:SetPoint("LEFT",separator,"RIGHT",5,0); subtitle:SetTextColor(.9,.9,.9)
    local subtitleFont,subtitleSize,subtitleFlags=subtitle:GetFont()
    if subtitleFont then subtitle:SetFont(subtitleFont,math.max(8,subtitleSize-3),subtitleFlags) end
    subtitle:SetAlpha(.95)
    local close=closeButton(titlebar,24,24,function() f:Hide() end); close:SetPoint("TOPRIGHT",f,"TOPRIGHT",-8,-8)
    tinsert(UISpecialFrames,"ComposedConfig")
    local listPage=CreateFrame("Frame",nil,f); listPage:SetPoint("TOPLEFT",0,-70); listPage:SetPoint("BOTTOMRIGHT",0,0); enableDrop(listPage)
    local appearance=CreateFrame("Frame",nil,f); appearance:SetPoint("TOPLEFT",0,-75); appearance:SetPoint("BOTTOMRIGHT",0,42); appearance:Hide()
    f.listPage=listPage; f.appearancePage=appearance
    local listTab,configTab
    -- The baseline spans the window, with an opening beneath the active tab.
    local tabLineLeft=f:CreateTexture(nil,"ARTWORK"); tabLineLeft:SetHeight(1); tabLineLeft:SetColorTexture(.28,.28,.28,1)
    local tabLineRight=f:CreateTexture(nil,"ARTWORK"); tabLineRight:SetHeight(1); tabLineRight:SetColorTexture(.28,.28,.28,1)
    local function syncTabLine()
        local selected=listTab.selected and listTab or configTab
        tabLineLeft:ClearAllPoints(); tabLineLeft:SetPoint("TOPLEFT",f,"TOPLEFT",1,-63); tabLineLeft:SetPoint("TOPRIGHT",selected,"BOTTOMLEFT",1,1)
        tabLineRight:ClearAllPoints(); tabLineRight:SetPoint("TOPLEFT",selected,"BOTTOMRIGHT",-1,1); tabLineRight:SetPoint("TOPRIGHT",f,"TOPRIGHT",-1,-63)
    end
    local function showTab(which)
        if dragIndex then stopDrag() end
        if f.activeEdit then f.activeEdit:ClearFocus() end
        f.rowsBox:ClearFocus(); f.addBox:ClearFocus(); f.menu:Hide(); closePrompt(f.prompt); f.deletePrompt:Hide(); f.exportPrompt.input:ClearFocus(); f.exportPrompt:Hide(); f.dropBorder:Hide(); f.dropState=nil
        listPage:SetShown(which=="list"); appearance:SetShown(which=="config")
        listTab.selected=which=="list"; configTab.selected=which=="config"; listTab:Paint(false); configTab:Paint(false); syncTabLine()
        if which=="config" then syncAppearance() else renderConfig(); refreshCounts() end
    end
    listTab=button(f,"Lists",95,25,function() showTab("list") end,"tab"); listTab:SetPoint("TOPLEFT",16,-39); listTab.selected=true; listTab:Paint(false)
    configTab=button(f,"Config",95,25,function() showTab("config") end,"tab"); configTab:SetPoint("LEFT",listTab,"RIGHT",5,0); configTab:Paint(false)
    syncTabLine()
    createAppearance(f,appearance)
    local lists=label(listPage,"Active list", "small"); lists:SetPoint("TOPLEFT",18,-9)
    f.profileButton=button(listPage,"",215,28,function() if f.menu:IsShown() then f.menu:Hide() else f.menu:Show() end end,"dropdown"); f.profileButton:SetPoint("TOPLEFT",16,-24)
    local arrow=f.profileButton:CreateTexture(nil,"ARTWORK"); arrow:SetSize(30,30)
    arrow:SetPoint("RIGHT",-3,0); arrow:SetTexture(MEDIA.."arrow.tga")
    f.profileButton.arrow=arrow
    local function setArrow(open)
        arrow:SetRotation(open and math.pi or 0)
    end
    setArrow(false)
    local new=button(listPage,"New/Import",100,28,function() f.menu:Hide(); prompt("new") end); new:SetPoint("LEFT",f.profileButton,"RIGHT",8,0)
    local rename=button(listPage,"Rename",82,28,function() f.menu:Hide(); prompt("rename") end); rename:SetPoint("LEFT",new,"RIGHT",5,0)
    local del=button(listPage,"Delete",72,28,function()
        f.menu:Hide(); if #db.profiles==1 then print("Composed: Keep at least one list."); return end
        closePrompt(f.prompt); f.exportPrompt.input:ClearFocus(); f.exportPrompt:Hide(); f.deletePrompt:Show()
    end); del:SetPoint("LEFT",rename,"RIGHT",5,0)
    local export=button(listPage,"Export",76,28,function()
        f.menu:Hide(); if f.activeEdit then f.activeEdit:ClearFocus() end
        closePrompt(f.prompt); f.deletePrompt:Hide()
        local encoded,err=exportList(profile()); if not encoded then print("Composed: "..err); return end
        local e=f.exportPrompt; e.input:SetText(encoded); e:Show(); e.input:SetFocus(); e.input:HighlightText()
    end); export:SetPoint("LEFT",del,"RIGHT",5,0)
    for _,target in ipairs({close,listTab,configTab,f.profileButton,new,rename,del,export}) do enableDrop(target) end
    local drop=CreateFrame("Frame",nil,listPage,"BackdropTemplate"); drop:SetPoint("TOPLEFT",16,-66); drop:SetSize(568,55)
    -- Use the ready-status hue while retaining each tint's original saturation,
    -- brightness and opacity. The ready color has green as its highest channel.
    local gr,gg,gb=colorCount(1,1)
    local hueMix=(gb-gr)/(gg-gr)
    local function greenTint(lo,hi) return lo,hi,lo+(hi-lo)*hueMix,1 end
    drop:SetBackdrop({bgFile=WHITE,edgeFile=WHITE,edgeSize=1}); drop:SetBackdropColor(greenTint(.1,.13)); drop:SetBackdropBorderColor(greenTint(.28,.42)); enableDrop(drop)
    local dt=label(drop,"Drag an item or equipment set anywhere in the window"); dt:SetPoint("LEFT",12,7); dt:SetTextColor(greenTint(.8,.9))
    local ds=label(drop,"Or manually enter an item ID / Shift-click an item link:","small"); ds:SetPoint("LEFT",12,-8)
    f.addBox=edit(drop,128,24); f.addBox:SetPoint("RIGHT",-68,0)
    local function submitItem()
        local text=trim(f.addBox:GetText()); local id=tonumber(text:match("item:(%d+)") or text)
        if id and id>0 and id==math.floor(id) and id<2147483648 then f.addBox:SetText(""); f.addBox:ClearFocus(); addItem(id) else print("Composed: Enter a valid item ID or item link.") end
    end
    f.addBox:SetScript("OnEnterPressed",submitItem)
    -- ChatEdit_InsertLink normally does not target custom edit boxes; a hook is installed below.
    local add=button(drop,"Add",54,24,submitItem); add:SetPoint("RIGHT",-7,0)
    local headers={{"ITEM",49,"TOPLEFT"},{"HAVE",423,"TOP"},{"TARGET",497,"TOP"}}
    for _,h in ipairs(headers) do local l=label(listPage,h[1],"small"); l:SetPoint(h[3],listPage,"TOPLEFT",h[2],-134); l:SetTextColor(.62,.62,.66) end
    f.scroll=flatScroll(listPage,548,324); f.scroll:SetPoint("TOPLEFT",16,-151); enableDrop(f.scroll)
    f.child=CreateFrame("Frame",nil,f.scroll); f.child:SetSize(548,1); f.scroll:SetScrollChild(f.child); enableDrop(f.child)
    f.empty=label(listPage,"Your list is empty. Drag an item or set here."); f.empty:SetPoint("CENTER",f.scroll,"CENTER",0,0); f.empty:SetTextColor(.62,.62,.65)
    f.bank=check(listPage,"Include bank",95,function(v) db.includeBank=v; refreshCounts() end); f.bank:SetPoint("BOTTOMRIGHT",-16,12)
    f.status=label(listPage,"","small"); f.status:SetPoint("LEFT",listPage,"BOTTOMLEFT",18,24); f.status:SetTextColor(.65,.75,.65)
    for _,target in ipairs({f.bank,f.addBox,add,f.scroll.bar}) do enableDrop(target) end
    -- Independent scrollable list selector; buttons are reused on each opening.
    f.menu=CreateFrame("Frame",nil,listPage,"BackdropTemplate"); local m=f.menu; m:SetFrameLevel(f:GetFrameLevel()+20); m:SetPoint("TOPLEFT",f.profileButton,"BOTTOMLEFT",0,-2); m:SetSize(215,204)
    m:SetBackdrop({bgFile=WHITE,edgeFile=WHITE,edgeSize=1}); m:SetBackdropColor(.075,.075,.075,1); m:SetBackdropBorderColor(.28,.28,.28,1); m:EnableMouse(true)
    local ms=flatScroll(m,191,194); ms:SetPoint("TOPLEFT",4,-4)
    local mc=CreateFrame("Frame",nil,ms); mc:SetSize(191,1); ms:SetScrollChild(mc); local choices={}
    m:SetScript("OnShow",function()
        -- Sort a view of the original indices, not the saved profile array.
        local order={}
        for i in ipairs(db.profiles) do order[i]=i end
        if not db.sortListsByAdded then
            table.sort(order,function(a,b)
                local an,bn=string.lower(db.profiles[a].name),string.lower(db.profiles[b].name)
                if an==bn then return a<b end
                return an<bn
            end)
        end
        for i,index in ipairs(order) do
            local p=db.profiles[index]
            local b=choices[i]
            if not b then b=button(mc,"",191,25,function(self) selectProfile(self.index) end,"choice"); choices[i]=b; b:SetPoint("TOPLEFT",0,-(i-1)*25) end
            b.index=index; b.selected=char.active==index; b:SetText(p.name); b:Paint(false); b:Show()
        end
        for i=#db.profiles+1,#choices do choices[i]:Hide() end
        local h=math.min(194,math.max(25,#db.profiles*25)); ms:SetHeight(h); ms.bar:SetHeight(h); m:SetHeight(h+8)
        mc:SetHeight(math.max(1,#db.profiles*25)); ms:SetVerticalScroll(0); setArrow(true)
    end); m:SetScript("OnHide",function() setArrow(false) end); m:Hide()
    local function dialog(w,h)
        local d=CreateFrame("Frame",nil,f,"BackdropTemplate"); d:SetSize(w,h); d:SetPoint("CENTER"); d:SetFrameLevel(f:GetFrameLevel()+40); d:EnableMouse(true)
        d:SetBackdrop({bgFile=WHITE,edgeFile=WHITE,edgeSize=1}); d:SetBackdropColor(.075,.075,.075,1); d:SetBackdropBorderColor(.45,.45,.45,1); d:Hide(); return d
    end
    f.prompt=dialog(440,218); local p=f.prompt
    p.title=label(p,"", "large"); p.title:SetPoint("TOPLEFT",16,-14)
    local nameLabel=label(p,"List name","small"); nameLabel:SetPoint("TOPLEFT",18,-40)
    p.input=edit(p,404,26); p.input:SetPoint("TOPLEFT",18,-56); p.input:SetMaxLetters(40); p.input:SetScript("OnEnterPressed",savePrompt)
    p.importLabel=label(p,"Import string (optional)","small"); p.importLabel:SetPoint("TOPLEFT",18,-94)
    p.importBox=edit(p,404,28); p.importBox:SetPoint("TOPLEFT",18,-110)
    p.importStatus=label(p,"Paste a Composed export to populate this list.","small"); p.importStatus:SetPoint("TOPLEFT",18,-149); p.importStatus:SetWidth(404); p.importStatus:SetWordWrap(true)
    p.importBox:SetScript("OnTextChanged",function(self)
        local text=self:GetText(); p.imported=nil
        if trim(text)=="" then p.importStatus:SetText("Paste a Composed export to populate this list."); p.importStatus:SetTextColor(.65,.65,.65); p.save:SetText("Create"); return end
        local imported,err=importList(text)
        if imported then
            p.imported=imported; p.input:SetText(imported.name); p.importStatus:SetText(#imported.items.." items ready to import."); p.importStatus:SetTextColor(.35,.85,.47); p.save:SetText("Import")
        else p.importStatus:SetText(err); p.importStatus:SetTextColor(1,.45,.35); p.save:SetText("Import") end
    end)
    p.input:SetScript("OnEscapePressed",function() closePrompt(p) end)
    p.importBox:SetScript("OnEscapePressed",function() closePrompt(p) end)
    p.importBox:SetScript("OnEnterPressed",savePrompt)
    local save=button(p,"Create",85,25,savePrompt); p.save=save; save:SetPoint("BOTTOMRIGHT",-14,12)
    local cancel=button(p,"Cancel",85,25,function() closePrompt(p) end); cancel:SetPoint("RIGHT",save,"LEFT",-5,0)
    f.exportPrompt=dialog(440,142); local e=f.exportPrompt
    local et=label(e,"Export list","large"); et:SetPoint("TOPLEFT",16,-14)
    local eh=label(e,"Press Ctrl+C to copy the selected string.","small"); eh:SetPoint("TOPLEFT",18,-42)
    e.input=edit(e,404,28); e.input:SetPoint("TOPLEFT",18,-61)
    e.input:SetScript("OnEditFocusGained",function(self) self:HighlightText() end)
    local function closeExport() e.input:ClearFocus(); e:Hide() end
    e.input:SetScript("OnEscapePressed",closeExport); e.input:SetScript("OnEnterPressed",closeExport)
    local ec=button(e,"Close",85,25,closeExport); ec:SetPoint("BOTTOMRIGHT",-14,12)
    local es=button(e,"Select all",85,25,function() e.input:SetFocus(); e.input:HighlightText() end); es:SetPoint("RIGHT",ec,"LEFT",-5,0)
    f.deletePrompt=dialog(320,105); local d=f.deletePrompt
    local dl=label(d,"Delete this list and all its items?"); dl:SetPoint("TOPLEFT",15,-18)
    local yes=button(d,"Delete",85,25,function()
        if dragIndex then stopDrag() end
        if f.activeEdit then f.activeEdit:ClearFocus() end
        table.remove(db.profiles,char.active); selectProfile(math.max(1,math.min(char.active,#db.profiles))); d:Hide()
    end); yes:SetPoint("BOTTOMRIGHT",-14,12)
    local no=button(d,"Cancel",85,25,function() d:Hide() end); no:SetPoint("RIGHT",yes,"LEFT",-5,0)
    f:SetScript("OnHide",function() if dragIndex then stopDrag() end; if f.activeEdit then f.activeEdit:ClearFocus() end; f.rowsBox:ClearFocus(); f.addBox:ClearFocus(); closePrompt(p); m:Hide(); d:Hide(); e.input:ClearFocus(); e:Hide(); f.dropBorder:Hide(); f.dropState=nil end)
    f:SetScript("OnUpdate",function(self,elapsed)
        dropFeedback(self)
        if not dragIndex then return end
        if not IsMouseButtonDown("LeftButton") then stopDrag(); return end
        local _,cy=GetCursorPosition(); cy=cy/f.scroll:GetEffectiveScale(); local top,bottom=f.scroll:GetTop(),f.scroll:GetBottom(); if not top or not bottom then return end
        local maxScroll=math.max(0,#items()*36-f.scroll:GetHeight()); local offset=f.scroll:GetVerticalScroll()
        if cy>top-18 then offset=math.max(0,offset-elapsed*350) elseif cy<bottom+18 then offset=math.min(maxScroll,offset+elapsed*350) end
        f.scroll:SetVerticalScroll(offset)
        if dragList~=items() or not dragList[dragIndex] then stopDrag(); return end
        local target=math.max(1,math.min(#dragList,math.floor((top-cy+offset-dragGrab+ROW_STEP/2)/ROW_STEP)+1))
        if target~=dragIndex then
            local item=table.remove(dragList,dragIndex); table.insert(dragList,target,item); dragIndex=target
            refresh()
        end
    end)
    f:Hide()
end
stopDrag=function()
    if not dragIndex then return end
    dragIndex=nil; dragGrab=nil; dragList=nil; refresh()
end
local function openConfig()
    createConfig(); if not config:IsShown() then renderConfig(); refreshCounts(); config:Show() end
end
local function toggleConfig()
    if config and config:IsShown() then config:Hide() else openConfig() end
end
local function makePanel()
    if panel then return end
    panel=CreateFrame("Frame","ComposedCharacterPanel",UIParent,"BackdropTemplate"); panel:SetFrameStrata("HIGH"); panel:EnableMouse(true)
    panel:SetBackdrop({bgFile=WHITE,edgeFile=WHITE,edgeSize=1}); panel:SetBackdropColor(.045,.045,.045,.93); panel:SetBackdropBorderColor(.26,.26,.26,1)
    panel.title=label(panel,"","small"); panel.title:SetPoint("TOPLEFT",8,-10); panel.title:SetWidth(105); panel.title:SetWordWrap(false); panel.title:SetTextColor(1,.82,.4)
    local settings=CreateFrame("Button",nil,panel); panel.settings=settings; settings:SetSize(25,21); settings:SetPoint("TOPRIGHT",-4,-4)
    local gear=settings:CreateTexture(nil,"ARTWORK"); settings.icon=gear; gear:SetSize(20,20); gear:SetPoint("CENTER"); gear:SetTexture(MEDIA.."cogs.tga"); gear:SetAlpha(.8)
    settings:SetScript("OnEnter",function() gear:SetAlpha(1) end)
    settings:SetScript("OnLeave",function() gear:SetAlpha(.8) end)
    settings:SetScript("OnHide",function() gear:SetAlpha(.8) end)
    settings:SetScript("OnClick",toggleConfig)
    panel.status=label(panel,"","small"); panel.status:SetPoint("RIGHT",settings,"LEFT",-5,0); panel.status:SetTextColor(.7,.7,.72)
    local empty=CreateFrame("Button",nil,panel); panel.empty=empty; empty:SetPoint("TOPLEFT",8,-30); empty:SetHeight(21)
    local text=label(empty,"Click here to manage list","small"); empty.textLabel=text; text:SetPoint("LEFT",0,0); text:SetTextColor(.65,.65,.65)
    empty:SetWidth(text:GetStringWidth()+2)
    empty:SetScript("OnEnter",function() text:SetTextColor(.9,.9,.9) end)
    empty:SetScript("OnLeave",function() text:SetTextColor(.65,.65,.65) end)
    empty:SetScript("OnHide",function() text:SetTextColor(.65,.65,.65) end)
    empty:SetScript("OnClick",openConfig)
    panel:Hide()
end
local popupHooked
local function popupVisible()
    return GearManagerPopupFrame and GearManagerPopupFrame:IsVisible()
end
local function syncPanel()
    if not character or not panel then return end
    if character:IsVisible() and not popupVisible() then
        if not panel:IsShown() then updateDisplay(); panel:Show(); refreshCounts() end
    elseif panel:IsShown() then panel:Hide() end
end
local function watchPopup()
    local popup=GearManagerPopupFrame
    if popup and popupHooked~=popup then
        popupHooked=popup
        popup:HookScript("OnShow",syncPanel); popup:HookScript("OnHide",syncPanel)
    end
    syncPanel()
end
attach=function()
    if not CharacterFrame then return end
    character=CharacterFrame; makePanel()
    if hooked~=character then
        hooked=character; panel:ClearAllPoints(); panel:SetPoint("TOPLEFT",character,"TOPRIGHT",5,0)
        character:HookScript("OnShow",syncPanel); character:HookScript("OnHide",syncPanel)
        character:HookScript("OnSizeChanged",function() if character:IsVisible() then updateDisplay(); refreshCounts() end end)
    end
    updateDisplay(); watchPopup()
end
local function init()
    ComposedDB=type(ComposedDB)=="table" and ComposedDB or {}; db=ComposedDB
    db.profiles=type(db.profiles)=="table" and db.profiles or {}
    if #db.profiles==0 then db.profiles[1]={name="Default List",items={}} end
    db.nextID=safeNumber(db.nextID,0,0,1000000000)
    for _,p in ipairs(db.profiles) do
        if type(p.id)=="number" then db.nextID=math.max(db.nextID,p.id) end
    end
    for _,p in ipairs(db.profiles) do
        if type(p.id)~="number" then db.nextID=db.nextID+1; p.id=db.nextID end
    end
    db.rowsPerColumn=safeNumber(db.rowsPerColumn,12,1,50); db.includeBank=db.includeBank==true
    db.sortListsByAdded=db.sortListsByAdded==true
    for k,v in pairs(appearanceDefaults) do if db[k]==nil then db[k]=type(v)=="table" and {v[1],v[2],v[3]} or v end end
    for _,k in ipairs({"background","border"}) do
        if type(db[k])~="table" then db[k]={appearanceDefaults[k][1],appearanceDefaults[k][2],appearanceDefaults[k][3]} end
        for i=1,3 do db[k][i]=math.max(0,math.min(1,tonumber(db[k][i]) or appearanceDefaults[k][i])) end
    end
    for _,k in ipairs({"backgroundAlpha","borderAlpha"}) do db[k]=math.max(0,math.min(1,tonumber(db[k]) or appearanceDefaults[k])) end
    -- One-time default migration: retain values that differ from the old defaults.
    if (tonumber(db.appearanceVersion) or 0)<3 then
        if db.iconSize==23 then db.iconSize=20 end
        if db.iconZoom==7 then db.iconZoom=10 end
        if db.fontSize==11 then db.fontSize=12 end
        db.appearanceVersion=3
    end
    -- Migrate only the previous default colors; preserve custom colors and opacity.
    if (tonumber(db.appearanceVersion) or 0)<4 then
        local bg, border=db.background,db.border
        if bg[1]==.045 and bg[2]==.045 and bg[3]==.055 then db.background={.045,.045,.045} end
        if border[1]==.26 and border[2]==.26 and border[3]==.3 then db.border={.26,.26,.26} end
        db.appearanceVersion=4
    end
    db.autoWrap=db.autoWrap~=false; db.iconSize=safeNumber(db.iconSize,20,12,48); db.iconZoom=safeNumber(db.iconZoom,10,0,25); db.fontSize=safeNumber(db.fontSize,12,8,24)
    -- Keep selection per character, while sharing list definitions across the account.
    ComposedCharacterDB=type(ComposedCharacterDB)=="table" and ComposedCharacterDB or {}; char=ComposedCharacterDB
    char.active=1
    for i,p in ipairs(db.profiles) do if p.id==char.activeID then char.active=i; break end end
    char.activeID=db.profiles[char.active].id
    SLASH_COMPOSED1="/composed"; SLASH_COMPOSED2="/comp"; SlashCmdList.COMPOSED=toggleConfig
    -- Allow standard modified-click item links to populate the optional item-entry box.
    if HandleModifiedItemClick and hooksecurefunc then
        hooksecurefunc("HandleModifiedItemClick",function(link)
            if config and config:IsShown() and config.addBox:HasFocus() and type(link)=="string" and IsModifiedClick("CHATLINK") then config.addBox:SetText(link) end
        end)
    end
    syncSets(); attach()
end
events:RegisterEvent("ADDON_LOADED"); events:RegisterEvent("PLAYER_LOGIN"); events:RegisterEvent("PLAYER_ENTERING_WORLD")
for _,ev in ipairs({"BAG_UPDATE_DELAYED","PLAYER_EQUIPMENT_CHANGED","BANKFRAME_OPENED","BANKFRAME_CLOSED","PLAYERBANKSLOTS_CHANGED","GET_ITEM_INFO_RECEIVED","PLAYER_REGEN_ENABLED","EQUIPMENT_SETS_CHANGED","EQUIPMENT_SWAP_FINISHED","UI_SCALE_CHANGED","DISPLAY_SIZE_CHANGED"}) do pcall(events.RegisterEvent,events,ev) end
events:SetScript("OnEvent",function(self,event,arg1)
    if event=="ADDON_LOADED" and arg1==ADDON then init(); return end
    if not db then return end
    if event=="UI_SCALE_CHANGED" or event=="DISPLAY_SIZE_CHANGED" then
        for frame in pairs(controlBorders) do sizeControlBorder(frame) end
    elseif event=="ADDON_LOADED" then if not hooked then attach() else watchPopup() end
    elseif event=="PLAYER_LOGIN" or event=="PLAYER_ENTERING_WORLD" then syncSets(); attach(); refreshCounts()
    elseif event=="EQUIPMENT_SETS_CHANGED" then syncSets(true); refresh()
    elseif event=="GET_ITEM_INFO_RECEIVED" then
        local found=false; for _,item in ipairs(items()) do if item.id==arg1 then found=true; break elseif item.kind=="set" then for _,id in ipairs(item.members) do if id==arg1 then found=true; break end end end end
        if found then refresh() end
    else refreshCounts() end
end)

-- Detect late-created or replaced popup frames even if an addon changes the UI.
local popupElapsed=0
events:SetScript("OnUpdate",function(_,elapsed)
    if not db or not character or not character:IsVisible() then return end
    popupElapsed=popupElapsed+elapsed
    if popupElapsed>=.15 then popupElapsed=0; watchPopup() end
end)
