# Changelog (NEEDLE CREW)

## 1.0.12 (not released yet)
Every player needs this version (protocol 39).
- Fixed: a guest near a smelter saw its arms and burner stand still and the pour start over again and again. The game runs
  the smelter on its factory core now, and a guest's copy read its clocks from there instead of the host's.
- Fixed, the same cause: a guest's wrappers, pulpers, presses, fabricators and other machines on the factory core stood
  still inside. Wrapped bales blinked, a pulper's door stuck and its splashing stopped for a good part of each cycle, and
  signs were wrong ("OUTFEED BLOCKED" on a running pulper, "NOTHING TO WORK" on a working fabricator). The host now
  says where each cycle is, and a guest near a machine is within a few hundredths of a second of it.
- Fixed: a guest's silo and wrappers did not count how long nothing came in or out, so their signs were missing.
- Fixed: on a guest the bales going into a biogas digester and the water sprayed on them were never shown, and a borehole
  pump and a pulper's drum turned out of step and jumped whenever the power changed.
- Fixed: on a direct connection (IP, not Steam) the host dropped a guest whose PC stood still for more than a few seconds
  while loading the yard, and the guest then walked about in a yard where nothing moved. Both sides now wait.
- Fixed: a guest rarely saw "FUEL RUNNING LOW", "NO WRAPPED BALES" and "NO FUEL DISCS" on generators, and a panel press
  looked stopped while it took its bales in.
- Fixed: what a silo, a wrapper or a paper machine holds stayed on a guest as it was when they joined. A paper machine with
  slabs in it could show "NO PULP SLABS" there.
- Fixed: a guest who drove the skyline crane drove only their own copy. A bite took 15,000 strands out of the pile and
  they never came anywhere. The guest's crane is the host's now, for one driver at a time. Raising and lowering its masts
  cost a guest parts and did nothing for the others.
- Fixed: a guest did not see the hay on an excavator's belts, stood in front of a turret that was somewhere else, and
  heard nothing of cranes, excavators, launchers and radars. A launcher throws a guest who jumps in, like the host.
- Fixed: a digester that was fed before a guest joined said "NO WRAPPED BALES" there instead of "BURNS FASTER THAN IT IS
  FED".
- Fixed: a smelter more than 32 m away from a guest moved its arms two seconds late, up to four. It keeps time now.
- Fixed: a panel press more than 40 m away from a guest counted as stopped there while it ran.
- Fixed: a guest did not hear hay and bricks land, loads go into machines, silos drop hay, robotic arms at the hay, rake
  engines, and next to nothing of a scanner. The host passes on what only its game makes a sound of.
- Fixed: nobody heard what a guest threw or dropped come down but that guest.
- Fixed, your own save: joining out of your own yard could write the host's rules, countdown or world into it. Your yard
  is saved before you join and left alone after that. If it cannot be saved you stay in it, and you also stay in it when
  the join fails.
- Fixed: QUICK LOAD by a guest loaded an old copy of the host's world. It asks the host for the world now.
- Fixed: a session that ended while the world was loading could leave a menu that did not react.
- Fixed: a guest's bucket or Forcetron took hay off a belt that stayed on the host's belt, so there were two of it.
- Fixed: bales and bricks in a wheelbarrow stayed behind when a guest took it.
- Fixed: a load of hay a guest ordered could be charged twice, also when two guests order at once. The same goes for a
  crane's mast two players pressed for in the same moment, up or down.
- Fixed: scrap a guest sold together with hay was not paid.
- Fixed: hay of a guest that touched only the edge of the plate around the scale was taken and not paid.
- Fixed: a pile a guest swept onto a belt right after it had grown lost the new hay.
- Fixed: a needle taken out of the cabinet or a clock could be of another kind for the others, or come back. Put back by
  another player it counted as a new find, and the host's save could give out one more of it.
- Fixed: a machine whose clock one player took the needle out of went on overclocked on the host.
- Fixed: hosting after you had been a guest, without a restart in between: a load on a belt vanished for a guest who put
  one of their own on it.
- Fixed: joining somebody while your own yard was still loading. The game crashed when the join came to nothing.
- Fixed: a guest kept the host's clean-up rules in a yard of their own while the host was back in the menu.
- Fixed: loose straw of another player that a spade or a fork scooped up fell through the ground when it was dumped. The
  toy shovel left it lying for the others as well.
- Fixed: a stroke on a paint board was missing for one player when another joined while somebody was drawing.
- Fixed: a clock's socket, a pulled plug, a colour changed by two players at once and a cut belt line did not reach
  everyone.
- Fixed: two players changed colours, clocks, tags, plugs or depot limits in the same moment and one change was lost for
  everybody. With clocks the needle that had just been put into a socket was gone for good.
- Fixed: needles in a clock's socket were not drawn for the others, and whoever painted with a colour of their own was
  put back on the first swatch each time somebody else changed a colour.
- Fixed: two players who took a needle out of a cabinet at the same moment ended up with one needle.
- Fixed: money, parts and needles came out wrong when two players did the same thing within half a second: took one
  building down, or one took it down while the other set it down elsewhere, put a socket on or took it off, pressed
  UPGRADE. It is paid once now.
- Fixed: the parts paid for an upgrade were lost when another player took the machine down, and in the host's save.
- Fixed: a lamp that falls off when the warehouse grows was paid back once per player.
- Fixed: two players who took one deck apart tile by tile got two decks in each other, and two who carried the same machine
  off to different places got two machines. The first change stands, the other is undone and settled.
- New: guests are told when the host starts to load a yard, and see how far it is and how long it has been loading. Until
  now that looked like a host still in the menu.
- Fixed: loose hay a guest threw onto the feed deck of a machine (compressor, pulper, pelletizer) or into a scanner never
  reached the host: it lay on the guest's screen only. The same with a wad thrown into a scanner, with parts thrown at
  an assembler and with loose hay poured into the open end of a covered conveyor.
- Fixed: hay a guest forked onto the sell stand's belt or a conveyor was partly lost, and the rest often not sold: when
  the straws beside the belt became a pile, the host took a pile off the belt for it.
- Fixed: a single straw of a guest that found no place on the sell stand's belt was gone without pay.
- Fixed: when a guest turned a loaded belt round, cut it or put a splitter into it, everything on it was gone.
- Fixed: ingots and other goods without hay that reached the sell stand on a belt were paid once for every player, and
  with a debt each hay sale could pay it off once for every player.
- Fixed: the load in the claw of an arm or a drone was gone when a guest took it down or moved it.
- Fixed: thin loose hay on a belt could be there twice after somebody had taken the belt down.
- Fixed: hay that had just joined a pile was lost when the pile changed hands.
- Fixed: a guest's bucket took thin loose hay off a belt again and again, while the host's belt kept it.
- Fixed: the hay in the vac of a guest who leaves lies in the yard now, and if the host leaves first the guest has it
  again next time.
- Fixed: in a yard with more belt loads than the game's limit, loads near a guest blinked and hay was given back twice.
- Fixed: loads in a bend were there once per player after somebody had taken the belt down or turned it round.
- Fixed: bales waiting in a tube launcher and scrap in an excavator were gone when a guest moved the machine.
- Fixed: what a guest sold at the stand counted twice on the market, so prices fell too early.
- Fixed: a tile taken out of a deck with something on it came back for everybody, with a second deck in the first.
- Fixed: after a door, a window or a roof hatch had been taken out, the others had two walls in that spot.
- Fixed: a hay lift whose direction or head a guest changed went on running the old way.
- Fixed: a belt gate at a bend was gone when a guest changed the belt behind the bend.
- Fixed: what a guest set on a machine in the first seconds after putting it up or moving it jumped back.
- Fixed: a belt pole made taller, the glass of a water pipe moved along and the price of a taller pillar or ladder or a
  door in a wall did not reach the others; the bends of a painted belt kept their colour there.
- Fixed: SELL in the shop could sell the bucket another player had in the hands, and FETCH brought it to your feet.
- Fixed: when somebody moved a machine, another of its kind could lose part of its price.
- Fixed: after a pole in the middle of a power line had been taken down, a new one there was joined to one side only.
- Fixed: the times of the first needle and of the full collection were wrong when a guest had found them, and a guest
  could see the celebration for the empty pile twice.
- Fixed: the host's game could crash on the way back to the title while machines were at work.
- Fixed: a guest who left with EXIT TO TITLE or pressed QUICK LOAD took what they carried or pushed out of the yard for
  everybody, and the host's QUICK LOAD took all loose items out of the guests' yards until the new one was there.
- Fixed: of several foundations put up on their side only the first one reached the others.
- Fixed: of two ramps, quarter pipes, leaning walls or markings built from the same point the second did not reach the
  others and turned the first one round there; of two triangles in one tile only one could be painted for all.
- Fixed: a second corner of a leaning wall that faced the same way moved the first one to its place on the other PCs.
- Fixed: when two players took the same triangle out of a tile at once, the other half went too.
- Fixed: of two signs back to back on one spot the second did not reach the others and turned the first one round there.
- Fixed: the same with a tight and a loose cable between the same two points, two marking lines of different width and
  two walls in one panel; of two gates on one post only one opened for the others.
- Fixed: a load that reached a bend or the end of a belt just as a guest turned the line round or joined the next belt to
  it was gone, or there twice.
- Fixed: loads fell off twice, once per player, where a belt had lost its next one and where the arms of a loaded
  T-junction were set by hand, and hay in a bend was there twice after a guest had covered the line.
- Fixed: what hay stairs were carrying was gone when a guest took them down.
- Fixed: in a sandbox yard the time of day set in the menu, held or faster, was not the same for all: the sky jumped.
- Fixed: a guest's vac hose outlet was gone after every new pile and every RESYNC.
- Fixed: the chat box opened over the shop or the tech tree, whose keys then heard what was typed; a click into the yard
  left it open while the letters moved the farmer; and typing in the crane's seat moved the crane.
- Fixed: pictures of photo mode showed the names, the chat and a second, headless farmer, and typing in the chat there
  moved the camera.
- Fixed: looking down in a session showed two bodies, the game's and the mod's; the mod's is only for builds without one.
- Fixed: a candle that had burned down cost its price once more for every guest.
- Fixed: the lamp on the delivery board was switched for one player only.
- Fixed: a chat box that was open during a RESYNC let the letters move the farmer.
- Fixed: with a part that blocked an assembler's belt, the guest's game could put it out a second time.
- Fixed: a needle lost on the sell stand could be buried again more than once.
- Fixed: the delivery truck took a wanted item out of a guest's hands or wheelbarrow when the guest only walked past it.
- Fixed: a needle that was put back into the stack could not be found again, and a guest's radar and detector did not
  see it.
- Fixed: a needle a guest threw stopped in mid-air, and one thrown into a machine's clock socket existed twice.
- Fixed: a guest on a direct connection could lose the host while the host loaded a big yard.
- New: the warehouse door, the yard gate and gates built into fences are open or shut for everybody.
- New: the others see and hear a fire somebody lights, and a guest's lighter burns heaps that are somebody else's.
- Fixed: guests could not take part in the ending. The hatch in the floor stayed shut for them.
- Fixed: a guest lost the tools it had bought or picked up, and the hay in its vac, at every RESYNC and new load. When a
  guest leaves, those tools stay in the yard.
- Fixed: a needle out of the pile that a guest held when the host saved and quit was gone. It is in the cabinet now.
- Fixed: buckets, barrows and tools a guest sold in the clearance sale came back.
- Fixed: the vac and the broom passed over loose straw of another player, a guest's broom over the host's bales and bricks,
  and the host's arms, drones and rakes over hay and scrap a guest had left lying.
- Fixed: a painted machine went back to its factory colours for the others when somebody upgraded it.
- Fixed: CLEAR THE FLOOR and RETURN NEEDLES TO THE STACK did nothing for a guest, or buried a second needle.
- Fixed: a needle in a player's vac still lay on the pile for the others.
- Fixed: what a guest built over came back inside the new building.
- Fixed: a guest's profile took over the host's clock prize, winter mark and richest yard.
- Fixed: two blueprints placed at the same time: one of them fell apart into loose pieces.
- Fixed: a cable laid along a wall around a corner carried no power for the others.
- Fixed: what a light panel is set to, and legs taken out from under a machine, did not reach the others.
- Fixed: the delivery board said nothing of the truck on its way on a guest, and a guest was not shown what a finished
  order unlocks.
- Fixed: the fire and dials of new machines stopped following the host on a guest after hours of building.
- Fixed over Steam: several full silos moved or taken down at once never reached the others.
- Fixed: a guest who built, bought or found something in the first second after coming in lost it.
- Fixed: bales in a wheelbarrow stood tilted after a guest put it down, and floated beside it while somebody pushed it.
- Fixed: a guest pouring hay beside a belt could make the host take hay off that belt.
- Fixed: after a session was closed, hay that landed on a belt in the same yard froze there.
- Fixed: a pile that had grown on a belt gave a guest who picked it up the hay it had before.
- Fixed: hay a guest threw onto a belt near its end was invisible for a moment, belts turned round showed their hay in
  the wrong place for up to two seconds, new belts could be empty for a second, and a queue in front of a jam slid into it.
- Fixed: a drawing out of a player's own sketchbook could replace the picture everybody was painting on.
- Fixed: pressing F8 several times loaded the yard several times.
- Fixed: a full disk could empty the career totals, the settings and the ban list, and a guest whose own yard could not be
  saved lost it when the host's came in.
- Fixed: a guest who presses QUICK LOAD while the host goes back to the menu, or while the session ends, was left in a dead
  copy of the yard.
- Fixed: a restored backup took over the countdown and prize of an older game in that slot, and the panel named the slot
  one too low.
- Fixed: INVITE FRIENDS on the page of public servers did nothing where the Steam overlay does not work.
- Fixed: a server whose Steam connection failed stayed in the public list.
- The installer puts sections that stand twice in override.cfg together, and says why when it cannot work.
- An update waits for the end of the session.
- Fixed: two half decks on one spot counted as one for the others.
- A crew with a very big factory can join and be brought back in step: the state goes over in pieces.
- Backups are written completely or not at all, and hold the pictures on the boards too.
- Fixed: a world restored from a guest's backup had hay from full belts lying on the floor (54 of about 1000 loads in a
  big factory), and a needle somebody else held in the hand when the host went away was gone. Loose straws count now too.
- The installer works in folders with brackets in their name, puts back the old version if an update fails, and only
  removes its own files.
- Fixed: a guest did not hear much of what the machines do: a wrapper's ring, a silo's motor, the start and the finished
  part of presses, pulpers, wrappers, fabricators and the like, rakes, robotic arms, and a scanner that finds a needle.
- The game stutters much less when another player moves or changes a building: a rake took 46 ms and takes 18 now, a power
  pole 54 -> 27, a water pipe 36 -> 7, a splitter with its belts 53 -> 34. All the yard's belt joints were worked out again
  each time.
- Signs like "NO HAY" and "OUTFEED BLOCKED" come and go on a guest within about a tenth of a second of the host's,
  out to 90 m. They were up to a second off.
- Machines near a guest are shown about 0.26 s behind the host instead of 0.4 on a good line, and on a bad one as far
  back as the belts, so hay and machine stay together. Drones are shown about 0.6 s behind instead of 0.75.
- Machines jump and stop much less for a guest over Steam (measured on a bad line, per 100 s of movement: jumps 21 -> 3,
  stops 20 -> 10). The host looks at every machine near a guest ten times a second now, it was four to five times, in the
  same time: at the parts that ever move, and at the others by turns. One machine's full refresh no longer holds up all
  the others, and a pause of a machine no longer counts as a slow line.
- Machine parts travel in a third of the space and in fewer messages, and of a silo's list only what left it and what
  came: over Steam a guest gets about 110 KB/s instead of 130 to 150 in a yard with 560 buildings.
- Fixed: hay lay in the yard twice when a guest covered one belt and took another loaded one down in the same moment.
- Fixed: a guest who turned a running belt round several times, or took it down, could make bales and heaps out of
  nothing: their game let out loads the host's belts did not have. A bale with a needle in it could exist twice.
- Fixed: what rolled on to a belt, a bend or a T-splitter in the moment a guest covered it, cut it or set it another way
  was lost, needles and metal as well. The same goes for what a drone had just put into its pod.
- Fixed: a bale could drop to the floor, or loose straw turn up at another belt, where a guest cut a loaded belt.
- Fixed: a depot drone that was carrying parts as a guest came in put them into the stock twice.
- Fixed: covering a belt with a refused bale waiting at its end gave back hay that still lay there.
- Fixed: a belt two players covered at once, or one player covered and uncovered at once, gave its hay back twice.
- Fixed: a guest who moved or took down drones, or set a T-splitter another way, could double or lose what was on them.
- Fixed: a leg taken out from under a belt, a pipe or a deck stayed there for everybody else.
- Fixed: a cancelled Steam join could cut off the next join by IP.
- Fixed: a guest who moved a machine whose belt found no other way, or took a loaded belt down and put it back at once, had
  every load on it twice.
- Fixed: a guest's own settings could keep the host's yard options after a session, for good after a crash. They are put
  back when the session ends or at the next start.
- Fixed: two players who built the same thing on the same spot in the same moment both paid for it.
- Fixed: two players who used the same free building in the same moment both had it for nothing.
- Fixed: a guest could take the clock's prize again after every RESYNC and every new load of hay.
- Fixed: of two decorations on the same spot the other players saw only one.
- Fixed: a guest's game stood still for a moment when a big group of pieces was taken down.
- Fixed: a drone a guest took down and put back at once had everything in its pod twice.
- Fixed: a guest's loose straw beside another player was gone when they left with EXIT TO TITLE or used QUICK LOAD.
- Fixed: taking the sell stand down or moving it could double what lay on its belt with three or more players.
- Fixed: what a guest sold in the first two seconds after the sell stand was put up was paid twice.
- Fixed: a sell stand or shop a guest took down and put back at once could vanish again for everybody.
- Fixed: a guest who took a load off a belt the host had just delivered could destroy the bale beside it, needle and all,
  and hay scooped into a bucket that way was there twice.
- Fixed: who joined while somebody pushed a wheelbarrow saw the bales float beside it.
- Fixed: the installer left the line of an old multiplayer mod in override.cfg when its folder had been deleted by hand.
- Fixed: what you did in your own yard while the host's world was still coming in could be missing from your save.
- Fixed: the host's game stood still for a moment when somebody took down hundreds of pieces at once.
- Fixed: depot parts of a machine two players took down in the same moment were paid back twice.
- Fixed: two guests with the same name both got the hay and the tools noted for that name, also somebody who came back
  after a crash while the old connection was still open. Each has a note of their own now.
- Fixed: RETURN NEEDLES TO THE STACK made two needles of one that was in a bale a guest carried.
- Fixed: a needle a guest had in the hand when the host saved could count as found twice, if the host then played on alone
  and the game crashed.
- Fixed: a yard option the host changed while a guest was loading did not hold for that guest.
- Fixed: the best sale, the best minute and the best combo came out too high with guests in the yard.
- Fixed: a guest who emptied the vac right before a RESYNC left that hay in the yard a second time when they went.
- Fixed: what hay stairs held was gone when a guest took them down and covered a belt in the same moment.
- Fixed: a guest's loose straw, on the ground, in the hand or on the spade or fork, was lost when that guest left or
  loaded the yard anew.
- Fixed: something a guest made or bought within seconds of a RESYNC could vanish.
- Fixed: joining while a new load of hay was coming into your own yard said the disk was full and used up the invite.
- Fixed: joining with the ESC menu open left the host's yard without sound until you were back at the title. When such a
  join failed, your own yard ran on behind the menu.
- Fixed: a guest who went back to the title while a RESYNC was coming in was pulled into the yard again.
- Fixed: a host who tried to join somebody lost the session even when the join was refused.
- Fixed: a guest who was loading did not see the lamp on the delivery board being switched, nor a fire that was burning.
- Fixed: after a guest had finished an order from the debug menu the truck could come for the next one with nothing to load.
- Fixed: a guest with the panel (F9) open did not see how far the host is with loading. The bar is in the panel as well.
- Fixed: a guest's game crashed or froze a second or two after the host had gone back to the title and loaded the yard
  again. Belts of the old yard were still on the game's list of running belts. The host's game could crash the same way.
- Fixed: what lay on a guest's copy of the sell stand's belt was sold once more when that guest left with EXIT TO TITLE or quit the
  game.
- Fixed: the reason why Steam cannot be used was shown in Spanish in every language.
- Fixed: joining somebody could stop the depots or all machines of your own yard, and take back a sale there.
- Fixed: a guest's ESC menu called the yard "Multijugador" in every language. It says the host's name for it now.
- Fixed: hosting a second time in the same yard, after a join that had failed: guests saw none of the items that were
  there before.
- Fixed: the player list on Alt, the state in the panel and the note about other mods were in English in every language.
- Fixed: F9 in your own yard while joining somebody left the mouse free, and clicking did not bring it back.
- Fixed: changing the graphics quality with a guest near your machines left them in full detail at any distance.
- Changed: a hay load a guest orders is ordered and paid for in the host's game, once. Before, both games booked it and
  settled up afterwards, and when two players ordered at once or somebody left meanwhile the money came out wrong.
  Everybody waits behind the loading screen while the load takes shape, as when you play alone. What a guest did in that
  time was lost or there twice.
- Fixed: with the host's ESC menu open the yard ran on while a new hay load took shape, and machines dug in half a pile.
- Fixed: a needle handed in just as a new load had landed was there twice.
- Fixed: two players paying off the debt at once paid it twice, or with money that was not there.
- Fixed: a guest's fire burned on for the others after that guest had loaded the yard anew.
- Fixed: hosting a second time in the same yard: guests did not hear a scanner find a needle any more.

## 1.0.11 (27 December 2026)
Every player needs this version (protocol 29).
- Fixed: **belt lines and pipes a guest built disappeared, and sometimes came back a minute later.** When
  one piece of a line was taken out or swapped (a splitter put into it is enough), every other PC took
  down the whole line. If that was the host's, the building check later removed it for the guest as well.
  Only the piece itself goes now.
- Fixed: two players who built a belt or pipe at the same moment got one line number for both. Taking
  one of them down took the other one too.
- Fixed: two players who made the same change to one building at the same moment both lost it, and what a
  player built while another player's building was still being put up could stay unknown to the others.
- Fixed: a door, window or belt port put into a wall, floor marks, tile finishes and the paint of single
  parts did not show for the other players until something else redrew them.
- A building of a guest's that the host has lost is sent to the host again, not taken down.
- Thrown items fly smoothly for the other players. The host sends the throw, both sides work out the same
  flight from it, and a new message only comes when the item hits something. A lost or late message no
  longer stops it in the air, and a correction fades in instead of a jump.
- Fixed: hay that lands on a belt stopped in the air for a guest and then jumped about 0.6 m onto the belt. It
  flies on until it lies there.
- Fixed: in a session a brick or some hay a machine threw out could vanish, in a big yard about one a minute. The
  game was just taking another item away and could not put the new one into the yard. It is put there a frame later.
- Fixed: what a guest carried or had thrown when it left the session jumped back for the others, by up to
  9 m, and hung in the air for a moment. It falls from where it was.
- Fixed: joining a friend out of your own yard threw away what you did there since the last save, also when
  the host turned you away. Your yard is saved first now, also by the button that closes the game after an
  update.
- Fixed: when the host changed a yard option (or GUESTS MAY USE F6) in a session, items a guest had put
  down could vanish again as "floor full". After a session the host's limit for items on the floor stayed
  in place of your own.
- Fixed: playing on after UPDATE NOW without a restart could mix parts of the old and the new version.
- Fixed: a cancelled join over Steam, or two clicks on CREATE LOBBY, left you in a lobby nobody plays in.
- Fixed: hay could be missing on a guest's belt behind a splitter until the next update, when it had gone the
  other way there.
- F8 (RESYNC): the host sends no belts to a guest that is still loading, so the world arrives sooner.
- Fixed: over Steam a guest never got the last part of the host's world (what changed while it loaded, loose
  needles, tech) in a yard with several full silos: the message was bigger than Steam takes. It is packed now.
- Fixed: another player's farmer sank up to 1.2 m into the ground after a jump or a fall and came up again
  half a second later.
- Fixed: a world restored from a guest's backup counted every mission as paid, so none of the open ones gave
  money or a building any more. A backup is also no longer written while the belts are stepping.
- Fixed: a guest's own yard options (tidy up, always day, limits for loose items) could be the host's after
  the next start of the game, and "pause in menu" could be off.
- Fixed: a guest's silo could keep showing old contents once it had less than 17 pieces left, or after it was put up
  anew. Its list is sent again every 30 s now, changed or not.
- Fixed: the hay in a dump hatch's tray did not go up and down for a guest with what is in it on the host.
- Installer: it finds the game in a Steam library whose path has letters like "ü" in it, no longer stops
  at a library on a disk that is not plugged in, and works when the zip was unpacked straight into the game
  folder. An install that fails leaves no override.cfg behind that names a mod which is not there.
- Tidied up the whole mod, about 3,900 lines less (12 %), with no change to how it plays: unused functions, old test
  switches and counters, checks made twice, copies of the same code, and long comments about past bugs. The bug report
  box (F11) and the logs notice are gone from the code, they never worked in NEEDLE CREW. The installer lost its part
  for the old "Turbo" belt library.
- New tests: what UPDATE NOW does with the downloaded zip, a guest leaving, a guest's backup and settings, paint boards
  and input doors, and how thrown hay flies.
- A little less work per frame in big yards: walls and roofs are left out where only moving machines or machine mouths
  are looked for, and the belt under a vac hose's outlet is no longer searched for at every step.
- Less stutter when another player takes down many pieces at once: they are looked up by where they stand, not by a walk
  through the whole yard for each. Sliding machine parts and items cost a guest a little less per frame.
- The test scripts share their start and tools (`dev/mp_testlib.gd`, `dev/mp_haylib.gd`), about 700 lines less.
- Less stutter while others build: several changes that arrive together are read once, not once each, and
  a guest's machines are held once a frame.
- A guest gets much less data: about 90 KB/s instead of 356 in a yard with 560 buildings while three
  players build, which is more than Steam sends by default, so everything came later and later. Machine
  values and digging are packed, money and statistics only go out when they changed, items nobody is
  within 35 m of are sent less often. A full silo's list no longer goes out at every wad, a machine's
  refresh leaves out what has arrived already, and a belt says only which items came and went.
- The market prices and the yard's other lists (paint, power tags, routes) are sent packed: 12.5 KB of prices every few
  seconds are 0.8 KB now.
- Less stutter when another player takes a belt line down or changes it (up to 79 ms, now 23): its
  pieces go in one step.
- Fixed: straw in the air came late over Steam. A lost message held up all the ones after it.
- Taken over from NEEDLE PARTY 1.3.2 to 1.3.5 (Luna and Lolfa), listed below under their own numbers.
  Among them: twice the send rate over Steam, and a guest who does not keep up gets fewer belt
  updates (everything could come many seconds late in a big yard); hay a guest puts into a machine by hand
  arrives; a guest's machines no longer work on their own beside the host's; paint boards on the new game version.
  Their anonymous logs are not in it.
- Fixed: hay and items on belts moved a little, stood and jumped for a guest (issue #14). A guest worked
  out by itself how far a row goes until the host's next update. In a queue that ran out early, so the
  row stood, and the next update made it jump. Guests now show belts a little later than the host
  (about 0.2 s, more on a bad line) and so mostly know where a row goes next: it glides there, over
  several belts at once. The guest's belt clock no longer leaps when an update comes quicker than
  usual, and a row that a splitter or a queue lets go sets off on time instead of up to 1 m late.
  Measured in a big factory with a guest at 40 fps, per 100 s of moving hay: stops 112 -> 22, leaps
  237 -> 8; leaps of over 25 cm in 30 s: 3354 -> 25, all at joints, where the game itself has them too.
- The host sends belts 20 times a second at most (it was up to once a frame).
- Fixed: pressing F8 (RESYNC) more than once crashed the guests' games, which looked like them being
  disconnected. A second world arrived while the first was still loading. A guest now finishes loading
  first and then enters the newest world, also after a new pile. The old yard stands still
  while the new one arrives, so nothing done in it reaches the new one.
- Fixed: a PC that was turned away or never said hello could still ask the host for the world and
  change things in it. Its messages are now ignored, and it is disconnected after 15 seconds.
- Fixed: items flew slowly and hung in the air for guests in a big yard, and a carried item trailed
  behind its player. Over Steam 60 moving items were sent at a time, by turns through the whole
  yard. Carried items, the ones near a player and fast ones now go first, twice as many fit, a
  lost message no longer holds up the others, and guests see the flight at its real speed.
- Fixed: over a slow connection a belt or pipe a guest had just built could disappear again on
  their side: a building list the host had written before that overruled it.
- mp_trace.log now says why a session was left.
- New: the yard vac's hose and the outlet at its end are now seen by everybody, with the hay it
  throws (issue #9). They were drawn only for the player who put them down.
- Fixed: hay a player blew into another player's bucket or wheelbarrow, by the vac's hose or
  straight from the vac, was lost: it was only counted on their own side. It now goes to the player
  who has the container.
- Fixed: straw thrown by hand or off a fork or spade into another player's bucket or wheelbarrow
  with a quick click was lost, and the number over the bucket did not change. It only counted
  while the button was held down. Only the container aimed at changes hands.
- Fixed: hay was lost when two players filled the same bucket or wheelbarrow and one of them used
  the vac or its hose. What the vac puts in now goes to the player who has the container.
- Fixed: hay from the vac's hose aimed at a belt, such as the sell stand's, often bounced off it
  onto the ground (for the host too; the game itself does this). Our own hose's hay now stays on
  the belt, and the hose waits with the rest of a big load until the belt has room again.
- Fixed: drones teleported on guests when they worked far from their pad. How often a guest heard of
  a drone went by the distance to its pad, not to the drone, and one lost packet then made it jump
  up to 2 m. Machines whose updates come late now slide instead of jumping as well.
- Less desync: buildings that differ between host and guest are now always put right, 48 at a time.
  Before, the repair gave up for five minutes when more than 16 differed, and tried each building
  only once. The check runs every 5 s instead of every 10 s. Buildings that only look different in
  the two lists are left standing.
- Fixed: a machine built anew because its row changed, or because the repair put it right, lost its
  power tag, pinned pole, paint, clock and blueprint group, for everybody.
- Fixed: needles in a machine's clock socket were doubled when another player's PC built the machine
  anew, and needles in its drawer were counted as lost. Parts paid from the depot came back once
  for every player when somebody took a building down.
- Fixed: a machine turned on its spot lost its clock and the needles in its clock socket for the others.
- Fixed: a power tag, plug, colour or clock set right after a machine was put down or moved could be
  missing for the others: it reached them before the machine did.
- Less desync: with many loose items moving at once, guests hear of more of them per second,
  and the contents of all buckets and barrows get their turn (a few that changed all the time kept
  the rest waiting).
- Fixed: SMOOTH BELTS was off since the game update of 20 December. The game has a new belt drawer
  and counts belt steps with a clock of its own, which the mod did not know: guests fell back to the
  game's drawing of their own belts, and rows sent to them were timed with the wrong clock. Guests
  see the host's belts drawn by the mod again. For the host and in single player the new game
  version draws belts smoothly itself, so the mod leaves them alone there (the panel says so).
- Fixed: hay from a guest's vac or its hose vanished when it went into the dump hatch. It now goes
  to the host's hatch, and the vac waits when that is full.
- Fixed: a guest joined with a copy of the host's hose outlet and of the hay in the host's vac.
- Fixed: no water flowed through a pipe another player ran onto a pulper. The pipe reached the
  others, the flange it makes on the pulper's drum did not, so on the host the pipe ended at a
  closed drum and the pulper stayed dry for everybody. Rejoining used to be the only way round it.
- Fixed: every building a guest placed wiped the host's power tags, power plugs, splitter routes,
  blueprint groups and own colours for the whole yard, and the empty lists then went to everybody.
  Buildings from other players are now added with the game's own function for a standing yard,
  which clears nothing.

## 1.0.10 (15 December 2026)
- Fixed: a needle a guest took from a scanner's drawer came back in the drawer (a fault of the
  1.0.9 test version, never released).
- Fixed: a guest reporting the debug menu (F6) turned achievements off for the host's run for
  good. Guests can now only open it when the host turns on GUESTS MAY USE F6 in the mod's
  settings (gear, off by default), and the host ignores a guest's report of it otherwise.
- Fixed: hay a guest threw straight into the sell stand (loose straw, a pitchfork load, bales,
  wads) paid nobody. The guest's own stand sold it, the mod took that sale back (hay is sold on
  the host only, so belt hay is not paid twice), and the host only heard that the hay was gone.
  The guest now hands that hay to the host at the stand's mouth, and the host's stand sells it
  for the crew. Items without hay and tools were already paid and are unchanged.
- Fixed: achievements never unlocked with the mod installed. The game turns them off for any game
  with a mod loaded: it finds the mod, takes the game off the leaderboards and marks the save.
  The mod now lets achievements through that mark; the leaderboards stay off for modded games as
  before. Career achievements (1M and 100M hay, $1M earned, 10 hours) count the game's career
  totals, which the game stops adding to in a modded game (they go to the leaderboards). The mod
  now keeps those totals for modded games in a file of its own (`needle_crew_career.cfg` in the
  game's user folder, never uploaded), and these achievements count the game's career plus the
  mod's. In a session that is the crew's digging and selling, as shown on screen. Opening the
  debug menu (or the game's debug mode) turns achievements off for that game, as before. The
  game's achievements page still says the game "used the debug menu or mods"; that is only text.
- Changed: a guest in a session earns achievements and career totals only with CREW
  ACHIEVEMENTS turned on. The host's world would otherwise hand a stranger's progress (stages,
  needle rows, the ending) to everybody who joins. The host is not affected. Crew achievements
  work again with this, and an achievement is only shared when the player's own game counts it.

## 1.0.9 (14 December 2026)
- New: crew achievements, off by default. With CREW ACHIEVEMENTS turned on in the mod's settings
  (gear), an achievement the game unlocks for another player during a session unlocks on your
  account too, with a card naming who earned it. That includes achievements the other player had
  already, so a crew member with everything unlocked still brings them to the rest. Anybody in the
  session can send one, so keep it off with strangers. Every player needs this version
  (protocol 14).
- Fixed: since 1.0.8 the game stuttered badly for a guest (about 7 frames a second with many
  scanners). The guest copied every scanner's needle drawer and compared it every frame, to see
  a needle taken out. It now compares the drawer as the game keeps it and only copies it when it
  changed. The check also shows up in the mod's slow-frame notes now (`machines.banks`).
- Fixed: hay on belts jumped forward in steps for a guest near a busy part of the factory. When the
  host's belt stream goes over its budget, belts 10 to 40 m from the guest get a word only every
  0.25 to 1 s, but the guest was told to move their rows for one belt step only (~0.1 s): the rows
  stood still for the rest of the time and jumped at the next word. The host now tells the guest to
  keep them moving until the next word is due. Host only: it helps guests on older versions too.
- Fixed: items and hay queued on a belt (into a machine, a jam or the next belt) moved in steps
  for a guest: a little, stop, jump, about eight times a second. The host told the guest only how
  much room a queue had at the belt's last step, not that the thing in front moves on during the
  step, so the guest's queue stood until the next word. The host's own smooth belt drawing already
  adds that room (that is why it looked fine for the host and in single player); the guest now
  gets it too. Faster belts showed it more. Host only.
- Fixed: belt items near a guest went a little, stood, jumped on, several times a second (worst on
  slower PCs). The host's belt updates reach a guest in bursts about every 0.1 s, but each update let
  the guest move the items for only ~0.06 s: in a test with the owner's factory the items stood in
  57-71 % of frames. The guest now carries them on for 0.15 s past an update (they still stop at a
  jam, a machine or the item ahead): 18 %, and nothing stands between updates. Guest only.

## 1.0.8 (9 December 2026)
- Fixed: needles a guest took out of a scanner's drawer were duplicated. The drawer's list only
  went from the host to the guest, so the needle came back into the guest's drawer a few seconds
  later and could be taken again and again. A guest's take (and a needle put back) now goes to
  the host, and the card is gone for everybody (issue #10).
- Fixed: the host's Forcetron could not pull items lying near another player. The mod puts the
  game's "on hold" mark on items near other players (so the floor clean-up spares them), and the
  Forcetron passes over items on hold. Items the host's Forcetron can reach no longer get that
  mark (they are close to the host, so the clean-up spares them anyway) (issue #6).

## 1.0.7 (9 December 2026)
- Fixed: on a guest, hay now and then vanished from belts (or a belt looked empty until F8), with
  hundreds of `remove_at` errors in the log. When the host's belt update found a doubled row on
  the guest's belt, that row was taken off twice: the second time took the next row of hay off
  instead, or failed at the end of the belt. Each row is now taken off once (issue #8).

## 1.0.6 (7 December 2026)
- Fixed: hay a guest forked onto a belt (the stand's belt or a conveyor) was lost: each load sold
  for about one strand. The straws a fork has just let go of were skipped when the guest's belt
  caught them. They now go to the host's belt and are sold there, like the host's own load.

## 1.0.5 (7 December 2026)
- CREATE GAME is now CREATE LOBBY (all languages): the button opens a Steam lobby, and the game
  itself starts after that, from CONTINUE, LOAD GAME or NEW GAME. The lobby messages say lobby too.
- The panel no longer squeezes its content when a scroll bar appears (small screens, long friend
  lists): the content keeps its width and a gap to the bar, and the header line is no longer cut off.
- Fixed: a guest's stand that sold hay (taken back since 1.0.3, the host sells all hay) still
  showed its payout popup, and now and then its sale still nudged the market prices on the host.
- Fixed: on a guest, hay piles on a belt were drawn at about 40 % of their size (piles looked tiny
  on the belt for the player who joined). They now look the same as on the host.
- Fixed: hay thrown onto the other player's pile (a fork or spade load onto the shared heap) never
  went into that pile: it stayed loose beside it, and the guest's was gone once they walked off.
  It now goes into the pile, for the guest and for the host.

## 1.0.4 (7 December 2026)
- Update hint: when a newer NEEDLE CREW is out, the note now names both versions and comes again
  each time you are back in the main menu (at most every 10 minutes), not only once while the game
  is still loading. F9, then UPDATE NOW installs it.
- Joining with a different version now says which versions ("host 1.0.4, you 1.0.3") and who has to
  update. A host whose guest has a newer version is told so too.
- Fixed: on a guest the hay sack vanished from the sell stand's scale after the host sold hay (it was
  held at the host's pose from the middle of the sack's hop, at size zero). The guest's stand now
  runs its own sack, and each host sale fills it by the same strands. The guest's price board is
  also written again when the market changes.

## 1.0.3 (6 December 2026)
- Fixed: hay a guest put on a belt vanished and was never sold. The guest's belt only mirrors the
  host's, so the old check (wait one frame for the belt's straw count to go up) never saw it go up
  and deleted every straw. A guest's straw that a belt catches now goes to the host's belt and is
  sold there, on the stand's belt and on placed conveyors, also when no other player is nearby.
- Fixed: a guest's own sell stand now and then sold hay that the host's stand sold as well (the
  host's hay too), and the money counted twice. All hay is sold on the host; a guest's stand
  takes such a sale back at once.
- The panel header and the public lobby text no longer mention F11: NEEDLE CREW keeps no logs to send.
- No error in the console when the game quits during a session.

## 1.0.2 (6 December 2026)
- Start playing from the panel: after CREATE GAME in the main menu, the panel offers CONTINUE
  (your newest save), LOAD GAME and NEW GAME, so there is no need to close it and find the menu.
- The lobby is readable in the main menu: the corner shows a card with everyone's name, where they
  are and what to do next. In the world it stays the small list in the bottom right.
- Installer: NEEDLE CREW banner, credits fit in their box, made by HyperVize.

## 1.0.1 (6 December 2026)
- The player list in the corner moved from the top right to the bottom right. At the top right it
  covered the game's own HUD (the pill under the income and the belts-full warning) on game 19.x.

## 1.0.0 (6 December 2026)
- Fork of NEEDLE PARTY 1.3.1: no anonymous logs; guest backups and restore; own update source.

# Changelog

All versions need every player on the same version; older ones are refused when joining.

## 1.3.5 (24 December 2026)

- Fixed: **a guest could not fill machines by hand** (compressor, silo, smelter, generator and every other machine with
  an opening). The hay disappeared for the guest and never arrived in the host's machine. Loose hay from the
  pitchfork now arrives too when the host is far away. Tested in hidden copies with compressors and a silo, hay tufts
  and loose hay; not yet in a real Steam session.
- Fixed: after the host's own game stood for a few seconds (loading, a long freeze), the host took every guest for
  "late" for about a second and left out belt updates for guests without exact belts. Now a guest counts as late only
  when it really does not answer, and an answer that gets lost on the way no longer counts against it.
- Changed: when a guest's belt catches a thrown item right after the guest built something, the item is handed to the
  host one frame later, outside the game's own belt work. (One guest's game crashed in such a moment; it is not known
  whether this was the cause.)
- Fixed: in a rare moment a thrown item that landed on a guest's belt was not handed to the host.

## 1.3.4 (23 December 2026)

- Players now read **who has to update**. When two versions do not fit, both the guest and the host see a message with
  both versions and what to do (F9, then UPDATE NOW), in all 12 languages. Before, the guest often only read "The host
  closed the game" and the host read nothing. Players who still have 1.3.0, 1.3.1, 1.3.2 or 1.3.3 see it too when they
  join a host with this version (tested with 1.3.0, 1.3.1 and 1.3.3 in hidden copies).
- The note that a new version is out is in your language now. It comes again when you host or join, and after an update
  it says that the game has to be started again.
- A guest who joins a host that cannot read its version no longer waits forever.
- Fixed: in very big worlds over Steam a guest could see everything many seconds late (36 s in one report). The mod may
  now send up to twice as much per second, and when a guest still does not keep up, the host leaves out repeated belt
  updates instead of piling them up. Measured in hidden copies on a narrowed line; the higher Steam limit is not yet tested
  in a real Steam session. With exact belts on, a guest on a line that is too slow can still fall behind.
- Fixed: in such a world, parts a guest had just built could disappear again for the guest while they stayed for the
  host.
- Fixed: two rare error lines on belts (a row taken off while the game's factory step still ran, an item already gone
  when it was handed over).

## 1.3.3 (22 December 2026)

- Fixed (game V20): **the host's game crashed as soon as a guest joined a world with a paint board in it.** 1.3.1 and
  1.3.2 have this fault (seen in five crash logs since 17 December). The game's paint boards keep a picture now
  instead of a list of strokes, and the mod still asked for the list. Painting while a guest was there hit the same
  fault.
- What is painted on a board reaches the other player again on game V20, in both directions. When both paint on one
  board at the same moment, both strokes stay; only where they paint over the same spot one of them wins, and both
  players see the same. A board that is moved keeps its picture for the other player, and a guest's strokes are in
  the host's save. Tested in hidden copies, not yet in a real session.
- A painting shown from a player's own sketchbook is still seen by that player only. In a session a guest's own
  sketchbook is not at hand, and a painting the guest keeps there is not in its own game later.

## 1.3.2 (20 December 2026)

- Game update of 20 December (V20.5, game build 27537364): tested with the test gate and the update tests in
  hidden copies, and in a real two-PC Steam session. A guest's exact belts run on it without the five-minute
  trial watch.
- Game update of 17 December (V20.4, game build 27482856): the mod loads fully again. On 1.3.1 its belt
  parts failed to load there, and the guest's exact belts switched off. Tested with the test gate in
  hidden copies.
- Fixed (V20.4): on a guest, the machines the game now runs on its new factory core (briquette presses,
  pelletizers, wrappers, paper machines and more) also worked on their own, and what they made reached the
  host as extra items: with a guest, those machines made about twice as much. A guest's machines now follow
  the host only, as before.
- Fixed (V20.4): with smooth belts turned off on a guest, the items on most belts were not drawn at all.
- On V20.4 the mod's own smooth belt drawing is off (the game's belt drawer changed): the game's normal
  belt drawing is shown. A guest's exact belts are not affected.
- Fixed: a guest who joined while the host stood up high (on a raised belt) started at the yard's spawn
  point, far from the host. The guest now lands on the floor next to the host.
- Fixed: when the connection dropped, a guest sent its messages to itself for a moment, and a host sent
  some messages to itself (errors in the log).
- New: a guest on another game version than the host is told so after joining, with both versions.
  Update both games in Steam. Nothing is refused.
- Fixed (game V20.4): a guest changed belt rows and machine settings while the game's own factory thread was still
  working on them (in about 4 of 10 frames). The game then printed a belt error now and then, and it may have caused a
  crash of the game's belt code. The mod now waits for the game's factory step first.
- Fixed: on a guest, an item the host's belt took stayed a real item for up to 0.7 s, until the belt showed it.
  It could be picked up there, and for that moment the guest had items the host no longer had. Now only a
  picture of it waits there.
- Fixed (game V20.4): on a guest, the game's straw could break when the host's straw went away while the game's
  belts were still working: the next shovel scoop printed errors ("already has a parent") and two straws shared
  one body. The mod now waits for the game's factory step before it takes or makes a straw.
- Fixed: when the other player tore down or built something on a building you held up with the build tool's move
  mode, putting it back printed errors ("Freed object"). The lift is now cancelled first, while everything is still there.
- Fixed (game V20.4): when an item of the other player landed on a belt (or went away) while the game's belts were
  still working, the game could not put the items at the belt ends into the world: "Parent node is busy" and
  "!is_inside_tree()" errors, many per minute in long sessions. The mod now waits for the game's factory step before
  it takes an item out of the world or puts one in.
- Fixed (game V20.4): on a guest, the mod set its power and machine values (generators' power, paper machines,
  compressors) while the game's factory step could still run; the game then finished the step inside the mod's
  work, and its belt watch and scanners printed errors ("k < 0", "!is_inside_tree()"). The guest's machine
  work now waits for the game's factory step first, as its belts already did.
- Fixed (game V20.4): when a guest joined, the host read its whole world for the guest while the game's
  factory step could still run. Two hosts crashed right there on 17 and 18 December (not reproduced). The
  world is now read once the factory step is done.
- Fixed: when the host tore down a building (seen with a depot) while a build change of the guest came in,
  the list of buildings was read with that building half gone ("!is_inside_tree()" in a power pole). The
  mod now waits until it is gone (up to 0.6 s).
- Fixed: an item the game made but could not put into the world (the game's own folding of items) printed
  "!is_inside_tree()" errors in the mod. The mod now takes such an item on when it gets into the world.
- Fixed (game V20): of the new paint and finish settings only the main colour reached the other player.
  Now also: a wall's, roof's or platform's finish, paint and finish per part, wall bays swapped for a door,
  window or belt port, glass, a platform's tile finishes, tile paints and floor marks, and the colours and
  brightness of fairy lights. Tested both ways in hidden copies (33 of 33 cases), not yet in a real session.
- Improved: with many walls, roofs or platforms near the host, the host checked their paint and look ten times a
  second (frames over 4 ms several times a second with 400 walls near). Paint, finish and the like are now checked
  every half second, spread over the frames; a change still reaches the other player within about 2 s.
- Improved: on a guest, items put on a belt to match the host sat out of order on about 1 belt in 30; now
  much less often, and only for a moment. The game sometimes printed a belt error after it.
- Fixed: an error in the log when the pause setting changed while a world was closing.
- Fixed: an error in the log when a guest closed the game during a session.
- Fixed: a crash a few seconds after the game started (or while playing) when the game's own log file had grown very big (over 2 GB, after a run with very many errors). A big log no longer costs a lot of memory when the anonymous log is made.
- Tested on the game update of 21 November (game build 26825799): smooth belts and a guest's exact
  belts now run on it as on the build before, without the five-minute trial watch.
- Fixed (game update of 21 November): on a guest, belts far from its player kept some items twice
  (on two belts, or twice on one) and items the host had passed on long ago, about 70 to 90 too many
  in a big yard. The guest's belts now hold each item once, as the host's do. The front item of a jam
  far away also no longer drops out of the guest's belt for up to 2 s when the host passes it on.
- Fixed: in a public game, a player of another multiplayer mod who joined stayed connected until they left,
  and the host's log filled with errors. The host now cuts such a connection after 10 seconds.
- Fixed: when a wrong item waited at a machine's input (for example a bucket on a briquette press's
  eco brick belt), a guest's machine said "no eco bricks" instead of "wrong load: take the bucket off".
  Guests now see the same warning as the host.
- Fixed: on a slow PC (around 20 frames a second) a guest's exact belts fell seconds behind the
  host and then switched off for the rest of the session. They now keep up and stay on.
- Fixed: when a guest's exact belts were off, an item on a belt could now and then vanish on the
  guest's screen (a row taken off twice).
- Fixed: in big worlds a guest's exact belts switched off after a while (about half an hour) with
  "rows without their fields". They now stay on.
- Fixed: when the game would not put a loose needle back on a guest's screen, the guest asked the
  host about it five times a second (and the game logged a warning each time). It now asks again
  after a pause that grows from 5 s to a minute.
- Fixed: after the world was sent again during a session (a new pile, RESYNC), a guest's exact belts
  came on and switched off again about a second later ("rows without their fields"). They now stay on.
- Fixed: on belts far from a guest (beyond about 45 m) a few items went missing on the guest's screen
  for up to two seconds where one belt hands them to the next.
- Fixed: the anonymous logs (logging only): the mod's work per frame after loading a world again, belt
  minute lines with negative numbers, a belt note every two seconds in big yards, and every item listed as
  deleted when a guest left.
- Fixed: when a machine on the host took an item in the same moment a guest grabbed it, the item could
  come back and be counted by the machine a second time.
- Fixed: a building the other player put down had another price on your PC (it counted as the first of
  its kind), and upgrades of depot drones, arms and scanners did not always reach the other PC. What a
  building cost is now the same everywhere (and goes into the host's save that way). Untested: the refund.
- Fixed: on a guest in a big yard the machines caused a short hitch every two seconds (7-16 ms on slow
  PCs). That work is now spread over several frames.
- Faster: when the other player builds or tears down a belt, a guest's hitch for the belts is now about a
  fifth as long (only the belts that changed are looked at again).
- Faster: the host no longer has a short belt hitch every second while a guest plays (3-12 ms, now
  spread over several frames).
- Faster: in a big yard the host's machines cause smaller hitches while a guest plays (the work every
  2 seconds and ten times a second is now lighter or spread over several frames).

## 1.3.1 (17 November 2026)

- Fixed: a guest's exact belts switched off for the rest of the session when the host's game stood
  still for a few seconds (for example while it prepares graphics after building a machine), or when
  few belts were moving. They now come back on by themselves.
- Fixed: when the host changed a machine (a cabinet door, a radar's tier, a switch) right after a guest
  changed the same one, the guest's old setting came back and undid the host's change.
- New settings page: the gear at the top right of the panel (F9) has SMOOTH BELTS and the anonymous
  logs switch.

## 1.3.0 (16 November 2026)

The big belt update. Belts now look the same and run smoothly on every PC, and guests see the host's
belts exactly. Everything is done in the mod's own scripts: no extra library and no game file
replaced. Everyone in the session needs 1.3.0.

### Belts
- **SMOOTH BELTS** (new, on by default, one switch in F9): belts are drawn smoothly for the host, the
  guests and in single player. Items no longer stop for a moment and then jump forward when the belt
  in front of them moves. Only the drawing changes, not how the belts work.
- **Guests see the host's exact belts:** near a guest (about 45 m) every item sits where the host
  has it. No more jumping, blinking, doubled or missing items on a guest's belts. Picking items up
  and the machines work as before.
- **Safe by itself:** on a game build it does not know yet, SMOOTH BELTS is watched for the first 5
  minutes and turns itself off on any problem, without a restart. The F9 panel shows what it does
  right now (on, off after a game update, off after a problem).
- Fixed: items that fell off a belt end in front of a full machine were made twice on a guest and
  counted on the host too (extra eco bricks out of nowhere).
- Fixed: items a guest put on a belt could vanish (for example 6 hay wads put on, 4 arrived).
- Fixed: a T-splitter's way in, switched by hand, never reached the other player, and a T-joiner's
  way out did not change its belts. The first switch by hand is no longer undone.
- Fixed: splitter door filters set by a guest let items out of a door the new filter shuts.

### Machines on guests
- **Fixed: machines stood still on guests when the host was not looking at them.** Machines near a
  guest now always move.
- Smoother machines: depot drones fly without stop-and-go, robot arms further away keep moving, the
  piston rake no longer shoots past its throw position, the briquette press runs at the right speed,
  and the sell stand's scale and money sack follow the host.
- Fixed: machine shadows twitched on guests.
- Machine jam meters no longer flicker.

### Shared between players
- Sell stand on guests: payout text, "selling too fast", new best, register sound and combo count,
  as on the host.
- Needle cabinet: the doors work both ways, a guest's end-button presses count, and only the host
  forges the key (guests see it carried to the hatch).
- Guests see rake throw limits, radar tier overrides, drone fill lamps, jump pad counters and each
  drone's status line (working, waiting, blocked, what it carries).
- A guest's depot "empty this item", drone pick filter and arm filter work at once.
- Fixed: in a sandbox run, two players buying the same upgrade at once got money back that was never
  paid.
- Fixed: a needle could be missing on a guest.

### Less lag
- The host no longer stutters every half second with a guest in a big yard.
- Belt sync, machine checks and pose sending are much cheaper. Building or taking something down
  costs the other player 8-13 ms instead of 17-50 ms.
- Many moving items: every item gets its updates in turn, so none of them stand and then jump.

### Other fixes
- A quick off-then-on switch click by a guest is no longer lost.
- No more error spam when the other player takes down a building or item you are aiming at, when
  pressing F8 while connecting, or from the panel's stripes.
- Sturdier start: if one part of the world sync does not fit a game build, only that part turns off.
- The demo build loads every part of the mod.
- install.bat and uninstall.bat also work with Windows Smart App Control turned on. Nothing is
  installed outside the game's mods folder. install.bat also removes a file left by early test builds.

## 1.2.21

For the game update of 13 November 2026.

- Fixed: on guests, machines whose animation starts again every cycle (the hay compressor's press, the biogas digester's feed and others) ran backwards for a moment or stood still. They now move with the host.
- **Selling stand:** guests see the sale animation when hay is sold.
- **Supply shop:** moving the shop or taking it down shows for everyone, like the sell stand.
- Fixed: moving the sell stand or taking it down only showed for the other players after they loaded the yard again. It now moves for everyone right away.
- **Needle radars:** each radar's tier and its upgrades are synced, either player.
- **Depot "no drones" switch** (per item): set by either player, it applies for everyone.
- The new yard options (metal cleanup, scrap cap, scrap decay, straw tuft cap) follow the host for everyone in the session, like the other yard rules, so a guest's game no longer cleans up things the host keeps.
- Old saves that the game sends round the metal detector mission first: where the mission list continues afterwards follows the host.

## 1.2.20

(1.2.19 was never released: everything from it is in here too.)

- Fixed: items a guest threw or dropped could vanish after a few seconds. The host's game cleans up the floor when it is full and only spared items near the host; now items near every player are spared.
- Fixed: taking an item off a belt as a guest could make it vanish from your hands, or pop back onto the belt for a moment. The host now takes exactly that item.
- Throwing feels smooth for guests: the guest's own game flies the item until it lands, then hands it to the host.
- Items that land on a belt no longer blink out for a moment on the guest's screen, and an item a machine eats disappears right away.
- Fixed: guests could make extra hay at belt ends that feed machines (like the hay stairs), and the host's machines then used it: hay from nothing.
- Guests see the hay in the robot arms' claws, and machines move across the whole yard for guests, not only close by.
- Guests: the rake panel shows its numbers and alerts (JAMMED, RAKING NOTHING, BELT FULL), and Back/Forward drive the rake. Fabricator moulds and depot drone lamps update. Taking down a drone no longer gives its load back twice.
- Demo: items and contracts sync again (part of the mod did not load on the demo).
- The bug report window (F11) closes when you click back into the game, so your keys no longer type into it.
- Better logs for finding bugs: host and guest logs line up in time, every item's life is noted, and F11 sends the last 30 seconds.

## 1.2.19 (not released, part of 1.2.20)

- **Public servers (experimental):** in the panel (F9) → PUBLIC SERVERS, join a server from the list or host your own. Only tested with 2 players so far; the first time you host, a note explains what can happen.
- **Kick and ban:** the host can remove players in the panel (F9). Ban asks once more, sticks to the player's Steam account and is kept on the host's PC only. CLEAR BANS undoes them.
- **New bug report window (F11):** in the mod's own style. Pick what kind of problem it is (lag, out of sync, broken, other) and write one line.
- **Smooth machines for guests:** machines like the press, pelletizer, compressor and wrapper now play their animations on the guest's own PC at full frame rate, instead of jumping 10 times a second. Pumps, pulpers and other machines with shader motion now run in step with the host.
- Fixed: big machines (skyline crane, paper machine, smelter, carbon kiln, fibre spinner, assembler) only had their first 120 parts synced, so most of their moving parts stood still for guests. Now up to 1000.
- Joining over Steam works for more friend pairs: if the lobby can't be entered, the mod connects straight to the host.
- Host and guest must now have exactly the same build (not only the same version number): a guest whose host has another build gets a clear message instead of jammed belts. A guest only starts following the host's belt hand-overs once the host really sends them.
- **Smooth moving machines for guests:** drones, robot arms, cranes and other moving parts are shown 0.2 s behind the host and slide between the host's positions, like other players in online games, instead of stopping and jumping. Measured: robot arms now move in 92% of frames on a guest (host 90%, before 43%), drones 99% (host 100%, before 77%).
- **New belt sync for guests:** the host sends nearby belts four times a second (all belts every two seconds) with every item's own id, place, gap and speed, and the guest writes them straight into its belts and restarts their step clock, so items continue without a jump. Joints between belts hand items on like the game does; only belt ends into machines wait for the host. Approach adopted from xRangerDE's Multiplayer Enhanced (MIT), adapted to the full game.
- Faster belts on the host: a belt is only sent when something on it changed.

## 1.2.18

- Smoother hosting: syncing the machines cost every host 3-4 ms ten times a second, even in small worlds. Now it costs about half as much (the slowest part of it, six times less). Laptop hosts also lose a small stutter every 2 seconds.
- New: **F11** sends a bug report. Write one line about what went wrong, and a log goes out from every player in the session at that moment. It needs the anonymous logs on.
- Crash logs now include the game's own crash findings: how the run ended, how long it ran, and what Windows recorded. Before, they held only a few lines.
- Logs show the game version.
- Fixed: a player with a very short name could blank normal words in their own log.

## 1.2.17

- Works with the game's Steam beta (EA V15.2) as well as the normal game.
- Fixed a crash on guests: when the world changed, the mod still asked the player what they were aiming at.
- RESYNC (F8) on a guest works: the new world gets the host's items and tables.
- Machine clocks: setting a machine back to 100% now shows for every player. Before, a pulper could stay at 1% on one PC.
- Game beta: depot limits and refused items work for every player.
- UPDATE NOW button in the panel (F9): one click downloads and installs a new version.
- Anonymous logs: clearer cards, and all logs of one lobby have the same session number.

## 1.2.14

Anonymous logs
- To make the mod better for big lobbies and big worlds, it sends anonymous logs every 30 minutes during multiplayer. No names, no Steam IDs, no chat, no screenshots, no saves, no personal information. The first start says so and lets you turn it off; the panel (F9) has the same switch.

Items
- A guest selling a bucket or wheelbarrow at the shop: it could come back and be sold again and again, for money.
- The shop bringing something to your feet moves it for everyone, not only on your screen.
- Rides falling off the end of a belt came out twice, once for each player: bales and ingots out of nowhere.
- The Forcetron lets go of an item the host removes, before it asks where that item is.
- A guest's machines really stop now. They kept working on the guest and their products reached the host as extra items, which copied things like eco bricks without anyone touching them.
- Taking something off a belt as a guest no longer clones it.
- What a building holds comes out once when it is taken down, not once per player.
- Two players grabbing one item in the same moment: one gets it, the other lets go.
- An item can no longer vanish because two players disagreed about who owned it.
- Pouring into a bucket works for every player, whoever put the bucket down.

Power and panels
- No more false "too little power" on a guest. A real shortage shows the same for everyone.
- Machine clocks and machine paint are no longer wiped when another player builds something.
- Machine panels match: work timers, warnings, counts, silo rates, money per minute.
- Cables strung or cut by hand between standing poles show for everyone.
- Scanner Drawer: turning the tube works for everyone and no longer jumps back.
- Upgrades on scanners, robotic arms and hay drones show on the other players' side.
- T-splitter: a closed lane shows on the other players' side.
- Tube launcher dial, work lamp switch, hay drone and crane zones, excavator aim: all work for guests.
- A host change to one machine setting is not undone by a guest changing another.

Buildings
- Free buildings from missions are shared: one player placing one uses it up for everybody.
- The players' buildings are compared now and then, and a guest puts strays right by itself.
- A belt gate shows for the other player. Before, it never got there.
- Signs, markings, belt hangers, belt meters and other fittings: every one reaches the other player, not only the first of each kind.
- Items spilled by laying or taking down a belt as a guest stay on the belts instead of falling on the host's floor.

Deliveries and the market
- The delivery truck shows the load for guests, also on a new contract or after joining mid-load.
- Deliveries board: contracts that want several items show the same counts for everyone.
- A contract signed by a guest stays signed.
- A guest's sales lower the prices for everyone. Records set by a guest count for everyone.

The rest
- Much less work per frame on a guest, for belts and machine settings. On a low frame rate the belts no longer fall behind.
- Esc never pauses a session, for any player, also if somebody turns the game's pause option on while playing.
- Machines on a guest no longer copy their materials for nothing. In a long session the graphics card ran out of room for them, which made the screen flicker.
- "Always day": the host's time of day no longer overwrites it on a guest.
- A guest sees the smelter's arms work.
- Looking at something else while the world loads: the game does not hold the mouse while it is in the background, and a click brings it back.
- An old Steam invite now says the game is gone, instead of a number.
- A guest can fire the needle radar, and its marks show for everyone.
- Paint boards: a stroke is not lost when another player's drawing arrives at the same moment.
- A guest's digging is not lost when the host's pile update arrives first.
- An item that lands after its last move got lost now ends up in the right place.
- A guest that disconnects while loading goes back to the menu without touching its saves.
- Guests get the new world when the host loads another save from inside a world.
- The host can stop hosting and play on: the guests' items work normally again.
- With three or more players: a leaving player's straw goes away, and a late joiner sees the straw already lying around.
- Smaller fixes: player list on quick Alt presses, mouse after closing panels, Enter in text fields, expired invites, Steam "join game" after leaving.

Performance
- Machine values go in a little per frame on a guest instead of all at once: fewer slow frames.
- Belts: only the belts that changed are sent and rebuilt, not every belt four times a second. Much less stutter on a guest and far less traffic.

## 1.2.2

- Connection is always through Steam's relay: the Direct option is removed.
- The panel fits the screen and scrolls inside instead of being cut off.
- First start: the NEEDLE PARTY button now appears after the language picker.

## 1.2.1

- Update check: when a newer version is out, the panel shows a button that opens the
  download page. Nothing is downloaded automatically.

## 1.2.0 — first public release

- **Smooth near busy factories**: machine animation sync now works within a time budget on
  the host and the guest. Measured with a player standing among the machines: host from
  15 ms (spikes to 99 ms) to about 6 ms, guest spikes from 233 ms to under 20 ms; machine
  part lists are built in one pass instead of re-walking every part.
- **Complete world for joining players**: after building the world it sends, the host also
  asks the game's own save builder and adds anything missing — this found the sell stand
  position, the yard rules and the sandbox flag, which guests never got before.
- **Moving the sell stand** is synced (either player).
- Turning belts around is confirmed to sync both ways (the game reports it as a building
  change); the brick machine's throw direction has synced since 1.0.2.
- The self test now compares every building's complete data, the barn/yard settings and
  item counts between host and guest — 0 differences on a Hayverest yard.
- Mod folder is now `mods/needle_party`; the installer moves older multiplayer mod
  folders into a dated backup.
- Clean repository layout, release script, documentation.

## 1.1.7

- **Safe join spot**: a joining player gets free floor next to the host that is not a belt,
  splitter or joiner. Before, a guest could land on a belt (stuck, then carried away) or
  inside a machine.
- **Connection switch**: *Direct* by default (lower ping, falls back to Steam's relay);
  *Steam relay* hides IP addresses. The host chooses, guests follow.
- A guest's loose straw that a belt really took is handed to the host (first part of
  upstream #17).

## 1.1.6

- Joining players no longer land in the hay pile (the old new-game start point).

## 1.1.5 — performance pass

- Measured with two copies of the game and the game's own stutter logger: **0 stutters**
  on host and guest (before: a 35–80 ms freeze every 2 seconds).
- At most one heavy sync job per frame; machine refresh, field checks and the hay-pile scan
  are spread over time.
- Silo contents travel compressed; guests apply belt updates in a free frame and skip
  unchanged ones.
- Loose straw: fixed a loop that deleted and re-sent up to 400 straws.
- Standing players do not re-send their position (keep-alive every 0.5 s).
- Built-in stopwatch: any sync job over 4 ms is logged by name.

## 1.1.4

- Fixed an 80 ms freeze every 2 s: the machine scan rebuilt every machine's part list in one
  frame (from the original mod).

## 1.1.3

- Fixed a loop that flooded the connection when the host refused a guest's machine value.

## 1.1.2 — every building checked against the game's save data

- Fittings synced: fans, jump pads, lights, work lamps, signs, markings, valves, belt gates,
  outlets; paint on all non-machine buildings.
- Shared state: depot stock (as changes, cannot be taken twice), depot limits, story
  progress, records; the hay market follows the host; the host's yard options apply.
- Keys moved off the game's own: panel F9, chat Enter, join invite F10.

## 1.1.1

- Machine jams synced (with the game's jam glow); day and night follow the host; more panel
  values (needles inside machines, generator kW, tanks, stats).

## 1.1.0

- Snapshot interpolation for other players' movement.
- New look: warm charcoal and hay amber, hazard stripe, spaced small caps.

## 1.0.x

- Yard tables synced (machine paint, power tags, routes, clocks, plugs, blueprint groups).
- Player list with ping, in-game friends list and invites, emotes over the farmer,
  Esc does not pause the session, silo stop/start and contents, every machine panel setting.
- Steam channel overflow fixed, unreliable poses, tool/item duplication fixed (upstream #21),
  guest hay and paper reach the host, one-click installer with backup and rollback.

Based on AleDev11's FindTheNeedle-Coop-Mod 0.19.5 (MIT).
