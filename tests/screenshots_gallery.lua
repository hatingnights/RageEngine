-- A window with every kind of control in every state, so that the theme can be checked by eye.
-- Run by tests\screenshots.ps1.
local f = createForm(false)
f.Caption = 'Controls'
f.Width = 660
f.Height = 460
f.Position = poScreenCenter

local function place(c, x, y, w, caption)
  c.Left = x
  c.Top = y
  if w then c.Width = w end
  if caption then c.Caption = caption end
  return c
end

local states = { { 'unchecked', cbUnchecked }, { 'checked', cbChecked }, { 'grayed', cbGrayed } }
for i, s in ipairs(states) do
  local y = 12 + (i - 1) * 26
  local a = place(createCheckBox(f), 12, y, 130, s[1])
  a.AllowGrayed = true
  a.State = s[2]
  local b = place(createCheckBox(f), 150, y, 150, s[1] .. ', disabled')
  b.AllowGrayed = true
  b.State = s[2]
  b.Enabled = false
end

local radios = createRadioGroup(f)
place(radios, 312, 8, 160, 'Radio group')
radios.Height = 84
radios.Items.Text = 'not selected\nselected'
radios.ItemIndex = 1

local group = createGroupBox(f)
place(group, 484, 8, 164, 'Disabled group')
group.Height = 84
local inside = place(createCheckBox(group), 8, 6, 140, 'checked inside')
inside.Checked = true
group.Enabled = false

local b1 = place(createButton(f), 12, 100, 92, 'Button')
local b2 = place(createButton(f), 112, 100, 92, 'Disabled')
b2.Enabled = false
local b3 = place(createButton(f), 212, 100, 92, 'Default')
b3.Default = true

local e1 = place(createEdit(f), 12, 136, 190)
e1.Text = 'edit field'
local e2 = place(createEdit(f), 212, 136, 190)
e2.Text = 'disabled field'
e2.Enabled = false

local c1 = place(createComboBox(f), 12, 170, 190)
c1.Items.Text = 'First choice\nSecond choice\nThird choice'
c1.ItemIndex = 1
local c2 = place(createComboBox(f), 212, 170, 190)
c2.Items.Text = 'Disabled combo'
c2.ItemIndex = 0
c2.Enabled = false

local lb = place(createListBox(f), 12, 204, 190)
lb.Height = 110
lb.Items.Text = 'list item 1\nlist item 2 (selected)\nlist item 3\nlist item 4\nlist item 5\nlist item 6\nlist item 7\nlist item 8'
lb.ItemIndex = 1

local cl = place(createCheckListBox(f), 212, 204, 190)
cl.Height = 110
cl.Items.Text = 'unchecked\nchecked\nunchecked\nchecked'
cl.Checked[1] = true
cl.Checked[3] = true

local lv = place(createListView(f), 412, 130, 236)
lv.Height = 184
lv.ViewStyle = vsReport
lv.RowSelect = true
local col = lv.Columns.add(); col.Caption = 'Name'; col.Width = 120
col = lv.Columns.add(); col.Caption = 'Value'; col.Width = 90
for i = 1, 5 do
  local item = lv.Items.add()
  item.Caption = 'row ' .. i
  item.SubItems.add(tostring(i * 100))
  if i == 2 then lv.ItemIndex = 1 end
end

local memo = place(createMemo(f), 12, 324, 390)
memo.Height = 56
memo.Lines.Text = 'A memo with two lines of text.\nThe second line.'

local pb = place(createProgressBar(f), 412, 324, 236)
pb.Height = 14
pb.Max = 100
pb.Position = 60

local tb = place(createTrackBar(f), 412, 346, 236)
tb.Max = 10
tb.Position = 4

local pc = createPageControl(f)
place(pc, 12, 388, 390)
pc.Height = 60
for _, name in ipairs({ 'First tab', 'Second tab', 'Third tab' }) do
  local t = pc.addTab()
  t.Caption = name
  local l = place(createLabel(t), 8, 6, nil, 'Page of the ' .. name:lower())
end
pc.ActivePageIndex = 0

local l1 = place(createLabel(f), 412, 392, nil, 'A label')
local l2 = place(createLabel(f), 412, 416, nil, 'A disabled label')
l2.Enabled = false

f.show()
lb.setFocus()
return true
