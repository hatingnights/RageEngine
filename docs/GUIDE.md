# RageEngine user guide

From the download to a first successful session, using the tutorial program that comes with RageEngine.

Work on single-player games you own, your own software, or software you are authorized to test. Do not use RageEngine on online games or to get around anti-cheat or licence protection. Changing a program's memory can crash it, so save your work first.

* [Download and first start](#download-and-first-start)
* [The main window](#the-main-window)
* [Open the tutorial and attach to it](#open-the-tutorial-and-attach-to-it)
* [Step 2: a value you can see](#step-2-a-value-you-can-see)
* [Step 3: a value you cannot see](#step-3-a-value-you-cannot-see)
* [Step 4: decimal numbers](#step-4-decimal-numbers)
* [Step 5: find the code that writes a value](#step-5-find-the-code-that-writes-a-value)
* [Step 6: pointers](#step-6-pointers)
* [Step 7: code injection](#step-7-code-injection)
* [Save your work](#save-your-work)
* [C code in scripts](#c-code-in-scripts)
* [Mono and .NET programs](#mono-and-net-programs)
* [Let an AI assistant help](#let-an-ai-assistant-help)
* [If something does not work](#if-something-does-not-work)

## Download and first start

1. From [Releases](https://github.com/hatingnights/RageEngine/releases), download `RageEngine-<version>-win64-portable.zip` and `SHA256SUMS.txt`.
2. Check the file before you run it. In PowerShell, in the download folder:

   ```powershell
   Get-FileHash .\RageEngine-<version>-win64-portable.zip -Algorithm SHA256
   ```

   The result must match the line for the zip in `SHA256SUMS.txt` (letter case does not matter).
3. Extract the whole folder somewhere you can write to. There is no installer; to remove RageEngine, delete the folder. Settings stay in `%APPDATA%\RageEngine` and in the registry under `HKCU\Software\RageEngine`.
4. Run `RageEngine-x86_64.exe`.

The binaries are not code-signed, so Windows SmartScreen may warn, and antivirus products can flag memory tools. RageEngine starts without administrator rights.

On the first start it asks which language to use (English is preselected), then whether you want to try the tutorial. Answer **Yes** to open the tutorial straight away; you can always open it later from the **Help** menu.

## The main window

![The main window](screenshots/main-window.png)

| Where | What it is |
|---|---|
| Top left | **Open process**, **Open** a table, **Save** a table |
| Top right | **Settings** (the settings inherited from Cheat Engine) |
| Left list | the addresses found by the last scan (**Found: N**) |
| Right column | **First Scan** / **Next Scan** / **Undo Scan**, the value, **Scan Type**, **Value Type**, scan options |
| Middle row | **Memory View** and **Add Address Manually** |
| Bottom list | the address table: the entries you keep, with **Active** (freeze), description, address, type and value |
| Status bar | the open process, the state of the MCP server, the version |

**Ctrl+K** opens the command palette; the **RageEngine** menu has the dashboard, the Data Inspector and the settings of the fork.

## Open the tutorial and attach to it

1. **Help > RageEngine Tutorial (x86_64)**. (**Help > RageEngine Tutorial** is the 32 bit one; everything below works the same way.)
2. In RageEngine, press **Open process** (the icon at the top left).
3. Open the **Processes** tab, pick `Tutorial-x86_64.exe` and press **Open**. The name of the process now shows at the top of the main window.
4. In the tutorial, press **Next** to go to step 2.

Each step shows a password at the top of its text. If you close the tutorial, type the password in the box of its first window to come back to that step.

## Step 2: a value you can see

![Step 2 of the tutorial](screenshots/tutorial.png)

The tutorial shows `Health: 100` and a **Hit me** button that takes some away. The goal is to set it to 1000.

1. **Value Type**: `4 Bytes`. **Scan Type**: `Exact Value`.
2. Type the health shown in the **Value** field and press **First Scan**. The list shows every place in memory that holds that number.
3. Press **Hit me** in the tutorial, type the new number in RageEngine and press **Next Scan**. Only the places that now hold the new number remain.
4. Repeat until one or very few addresses are left.
5. Double-click the address: it moves to the address table at the bottom.
6. Double-click its **Value**, type `1000`, press Enter.

The tutorial's **Next** button becomes available.

**Freezing.** Tick the **Active** box of an entry and RageEngine keeps writing its value, so the program cannot change it for long. Untick it to let go.

## Step 3: a value you cannot see

Here you only see a bar. The value is between 0 and 500.

1. Press **New Scan** (the first scan of step 2 is still there).
2. **Scan Type**: `Unknown initial value`, **Value Type**: `4 Bytes`, **First Scan**.
3. Press **Hit me**. Choose the scan type `Decreased value` and press **Next Scan**.
4. Repeat: **Hit me**, **Next Scan**. When the program did nothing, `Unchanged value` also removes wrong candidates.
5. When few addresses are left, take the one whose value is between 0 and 500, add it to the table and set it to `5000`.

## Step 4: decimal numbers

Health is a `Float`, ammo is a `Double`. Both have to be 5000 or more.

1. **New Scan**, **Value Type** `Float`, `Exact Value`: scan for the health shown, press **Hit me**, **Next Scan** with the new number. Add the address and set it to `5000`.
2. **New Scan**, **Value Type** `Double`, and the same for the ammo with **Fire**. Untick **Fast Scan** for this one, as the tutorial suggests.

## Step 5: find the code that writes a value

The value moves every time the program starts, so an address alone is not enough. Find the instruction that writes it.

1. Find the value as in step 2 (`4 Bytes`, exact value, **Change value**, **Next Scan**) and add it to the table.
2. Right-click the entry and choose **Find out what writes to this address**. RageEngine asks to attach its debugger to the process: answer **Yes**. A window with an empty list opens.
3. In the tutorial press **Change value**. The instruction that wrote the value appears in the list.
4. Select it and press **Replace** to turn it into instructions that do nothing (NOP). Confirm the name it proposes; the change goes to the code list in **Advanced Options**, where you can restore it.
5. Press **Stop**, then **Close**.
6. Press **Change value** again: the number no longer changes and **Next** becomes available.

## Step 6: pointers

Some values live in memory that is allocated while the program runs. A **pointer** is a fixed place that holds the current address: find it once and it keeps working.

1. Find the value (`4 Bytes`, exact value, **Change value**, **Next Scan**) and add it to the table.
2. Right-click it, **Find out what accesses this address**, then press **Change value**. If the list stays empty, see [the code finder shows nothing](#if-something-does-not-work).
3. Select an instruction and press **More information**. Take one such as `mov [rdx],eax`, where the register between the brackets is not overwritten by the instruction itself (`mov eax,[rax]` gives a wrong guess). The window says what value the pointer probably holds; a number after `+` inside the brackets is the **offset**, otherwise it is 0.
4. **Stop** and **Close** the list. **New Scan**, tick **Hex**, and scan for that value (`4 Bytes`, or `8 Bytes` if it has more than 8 digits). Addresses shown in green belong to the program file itself and stay put between runs.
5. Press **Add Address Manually** and tick **Pointer**. Type the green address (for example `"Tutorial-x86_64.exe"+353B00`) in the lower field and the offset in the small field between `<` and `>`, then **OK**.
6. Set the new entry to `5000`, tick **Active**, and press **Change pointer** in the tutorial. **Next** becomes available.

RageEngine can also search for pointer paths by itself: right-click an entry, **Pointer scan for this address**.

Step 8 is the same idea repeated: a pointer to a pointer to a pointer. Follow each level as above until you reach a green address.

## Step 7: code injection

The **Hit me** button takes 1 from your health. The goal is to make it add 2, by changing the code.

1. Find the health (`4 Bytes`, exact value), add it, right-click, **Find out what writes to this address**, press **Hit me** once.
2. Select the instruction that appears and press **Show disassembler**. The Memory Viewer opens on it. **Stop** and **Close** the list window. Note the address of the instruction.
3. **Tools > Auto Assemble** (Ctrl+A), then **Template > Full Injection**. Confirm the address it proposes.
4. The script has two sections. `[ENABLE]` allocates memory, puts your code there and jumps to it; `[DISABLE]` puts the original bytes back. Under `code:` you find the original instruction, a `sub` of 1. Replace `sub` with `add` and `01` with `02`, keeping what is between the brackets.
5. **File > Assign to current cheat table**, and close the editor.
6. In the address table, tick **Active** on the new script entry. Press **Hit me**: the health goes up by 2 and **Next** becomes available.
7. Untick the entry to undo the change.

**If the tutorial closes at step 6.** This happened twice in testing, with the debugger of step 1 still attached. Start the tutorial again, enter the password `013370`, attach to it, and skip the code finder: in **Memory View** press Ctrl+G, go to the address you noted, then continue from step 3. Without the debugger the same script works.

The template's header comment includes your Windows account name: delete it before you share a script or table.

A full injection is tied to one version of the program. **Template > AOB Injection** finds the place by its bytes instead, and survives small updates better.

## Save your work

**File > Save** writes a cheat table (`.CT`) with the address table and scripts; **File > Load** reads it back. Tables can contain Lua and Auto Assembler scripts that run with your rights: open only tables you trust.

## C code in scripts

The Auto Assembler can compile C into the target (with the Tiny C Compiler). A `{$C}` block holds C functions; symbols are shared with the assembler. With the tutorial open: in **Memory View**, **Tools > Auto Assemble**, paste this, then **File > Assign to current cheat table** and tick the entry:

```
[ENABLE]
{$C}
int rage_answer(int x) { return x * 6; }
{$ASM}
registersymbol(rage_answer)
[DISABLE]
unregistersymbol(rage_answer)
```

To call it, open **Memory View > Tools > Lua Engine** and run:

```lua
print(executeCodeEx(0, 5000, getAddress('rage_answer'), 7))   -- 42 on a 64 bit target
```

On a 32 bit target use `1` (cdecl) as the first argument.

Two more tools:

* `{$CCODE name=RCX}` inside injected code runs C with registers as variables, and writes the changes back:

  ```
  {$CCODE value=RCX}
  value = value * 7;
  {$ASM}
  ```

* Lua `compile('int f(int x) { return x * 3; }')` builds C and returns the addresses of its symbols.

C code runs inside the target process: a mistake there crashes that process.

## Mono and .NET programs

When the open process runs on the .NET runtime or on Mono, a menu appears before **Help**, named **.Net**, **Mono** or **Mono/.Net**:

* **.Net Info** (Ctrl+Alt+N) lists modules, classes, fields and methods of a .NET program.
* **Activate mono features** injects the Mono collector into the process; **Dissect mono** (Ctrl+Alt+M) shows its classes. These appear for Mono.

The .NET tools were tried on .NET Framework 4.x and .NET 9. The Mono tools were tried only against a stand-in runtime, and IL2CPP not at all.

## Let an AI assistant help

RageEngine has a built-in MCP server: an assistant such as Claude Code can scan and read the tutorial with you, after you approve it. **MCP > Start MCP Server**, then follow [Connecting a client](MCP.md#connecting-a-client). A window asks what you allow; **MCP > Revoke AI access** ends it at any time.

## If something does not work

| Problem | What to try |
|---|---|
| The program cannot be opened, or reading gives `??` everywhere | It may run as administrator: start RageEngine as administrator. Protected system processes stay out of reach. |
| The first scan finds nothing | Wrong **Value Type**: try `Float`, `Double`, or `All`. Check that the right process is open. |
| Too many addresses remain | Change the value again and **Next Scan**; `Unchanged value` scans also help. |
| The value changes back | The program writes it again: tick **Active**, or find what writes to it (step 5). |
| The code finder shows nothing | Seen after an earlier search in the same session. Close the list, open **Memory View > Tools > Lua Engine**, run `detachIfPossible()`, and search again. |
| The address is wrong after a restart | Use a pointer (step 6) or a script that finds the code by its bytes (step 7). |
| The program crashes after a change | Untick the script, restart the program, and check the value type and the code you wrote. |
| Windows warns about the download | The binaries are unsigned. Compare the SHA-256 sum, or [build from source](../README.md#building-from-source). |

The Windows dialogs that pick files, colours and fonts keep the light look.
