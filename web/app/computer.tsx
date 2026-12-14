const ink = "#161615";
const paper = "#f9f8f4";

// Text tiles keep the grain aligned to the planes of the case.
function Texture({ id, rows, invert = false }: { id: string, rows: string[], invert?: boolean }) {
  const width = rows[0].length * 5;
  return (
    <pattern id={id} width={width} height={rows.length * 8} patternUnits="userSpaceOnUse">
      <rect width={width} height={rows.length * 8} fill={invert ? ink : paper} />
      {rows.map((row, i) => (
        <text key={i} x="0" y={7 + i * 8} xmlSpace="preserve" textLength={width} lengthAdjust="spacingAndGlyphs"
          fontFamily="monospace" fontWeight="bold" fontSize="9" fill={invert ? paper : ink}>{row}</text>
      ))}
    </pattern>
  );
}

function Keyboard() {
  const rows = [
    [1,1,1,1,1,1,1,1,1,1,1,1,1,2],
    [1.5,1,1,1,1,1,1,1,1,1,1,1,1,1.5],
    [1.75,1,1,1,1,1,1,1,1,1,1,1,2.25],
    [2.25,1,1,1,1,1,1,1,1,1,1,2.75],
    [1.25,1.25,1.25,6.5,1.25,1,1.25,1.25],
  ];
  return (
    <g transform="matrix(1 .125 0 1 16 463)" stroke={ink} strokeLinejoin="round" strokeWidth="3">
      <path d="M0 0L69-57H380V-39L314 15H3L0 12Z" fill="url(#medium)" />
      <path d="M315 0L380-57V-39L314 15Z" fill={ink}/>
      <path d="M0 0L69-59H379L315 0Z" fill={paper}/>
      <g transform="matrix(1 0 -1.1 1 72 -56)" strokeWidth="2">
        <rect x="-4" y="-1" width="300" height="52" fill={ink}/>
        {rows.map((row, r) => {
          let x = 0;
          return row.map((size, i) => {
            const left = x;
            x += size * 19.4;
            return <g key={i} transform={`translate(${left} ${r * 10 - 6})`}>
              <rect width={size * 19.4 - 1} height="8" rx="1" fill={paper}/>
              {size < 2 && <path d="M4 4h4" strokeWidth="1" />}
            </g>;
          });
        })}
      </g>
      <path d="M4 4h305" stroke={paper} strokeWidth="3" />
    </g>
  );
}

function Babbage() {
  return (
    <g fill={paper} transform="translate(177 104) scale(4.05)">
      <g className="hat">
        <path d="M9 12V7h1V5h1V4h2V3h2V2h8v1h2v1h2v1h1v2h1v5H9ZM5 12h2v1h2v1h20v-1h2v-1h2v3h-2v1h-2v1H9v-1H7v-1H5Z"/>
        <path d="M12 9V7h1V6h2V5h1v2h-2v2Z" fill={ink}/>
      </g>
      <g className="eyes">
        <path d="M11 20h3v1h1v5h-1v1h-3v-1h-1v-5h1ZM24 20h3v1h1v5h-1v1h-3v-1h-1v-5h1Z"/>
      </g>
      <path fillRule="evenodd" d="M22 18h7v1h2v2h1v6h-1v2h-2v1h-7v-1h-2v-2h-1v-6h1v-2h2Zm0 1.5v1.2h-1.5v6.6H22v1.2h7v-1.2h1.5v-6.6H29v-1.2Z"/>
      <path d="M31 26h2v2h-2zm3 2h1.5v2H34zm2 3h1.5v2H36zm0 3h1.5v2H36zm-1 3h1.5v2H35z"/>
      <path d="M4 32h2v2h2v-1h2v-1h2v-1h5v1h3v-1h5v1h2v1h2v1h2v-2h2v3h-1v1h-2v1h-6v-1h-3v-1h-2v-1h-1v1h-2v1h-3v1H7v-1H5v-1H4Z"/>
    </g>
  );
}

function Spark({ x, y, size }: {x: number, y: number, size: number}) {
  return (
    <g transform={`translate(${x} ${y}) scale(${size / 13})`}>
      <path className="spark" d="M6 0h1v3h1v2h2v1h3v1h-3v1H8v2H7v3H6v-3H5V8H3V7H0V6h3V5h2V3h1Z"/>
    </g>
  );
}

export function Computer() {
  return (
    <svg className="computer" viewBox="0 0 640 548" fill={ink} role="img" aria-label="Brok Bot wearing a bowler hat and monocle on a vintage Macintosh screen">
      <defs>
        <Texture id="light" rows={[".   .   .   ", "  .   .   . "]} />
        <Texture id="medium" rows={["+.:+:.-.+.", ":.+.:+.:.+"]} />
        <Texture id="shade" rows={["#%X+%#X#","%+##%=%X","X%#@X##+"]} />
        <Texture id="dark" rows={[".:-. : .+.", " . +.::. ."]} invert />
        <pattern id="stripe" patternUnits="userSpaceOnUse" width="4" height="4">
          <path d="M0 1H4" stroke={paper} opacity=".09" />
        </pattern>
      </defs>

      <Spark x={42} y={132} size={38}/><Spark x={552} y={74} size={32}/>
      <Spark x={579} y={257} size={48}/><Spark x={64} y={326} size={22}/>
      <Spark x={28} y={298} size={12}/><Spark x={586} y={55} size={12}/>
      <path d="M78 65h12m-6-6v12m477 114h14m-7-7v14M36 246h9m-4-4v9m568-142h8m-4-4v8" stroke={ink} strokeWidth="2"/>

      {/* Ground, feet, and the coiled keyboard lead */}
      <path fill="url(#medium)" d="M28 392h70v-8h68l354-26 92 26-39 8h61l-12 8h-54v8l-42 8h58v8H473l-82 36-77 74-196-32-90-12H5v-8h31l32-24 59-28-42-19H28Z"/>
      <path d="M42 400h116m-73 9h74m-53 8h99m222 7h107m-33-25h54m31-5h36M1 483h48m290 35h35" stroke={ink} strokeWidth="2"/>
      <path d="M99 391l289 52 166-63-140-18ZM15 475l314 48 95-69-73-3Z"/>
      <g fill="none" stroke={ink} strokeWidth="5" strokeLinecap="round" strokeLinejoin="round">
        <path d="M129 367C35 343 41 425 129 421S210 440 217 449"/>
        {Array.from({length: 14}, (_,i) => <ellipse key={i} cx={110+i*5} cy={421+i*i*.035} rx="4.5" ry="8" strokeWidth="2.6"/>)}
      </g>

      {/* Right side and top of the shell */}
      <g stroke={ink} strokeWidth="4" strokeLinejoin="round">
        <path d="M133 353v38l251 36 118-57v-32Z" fill="url(#shade)"/>
        <path d="M133 352v34l247 36v-33Z" fill="url(#medium)"/>
        <path d="M122 52L236 15Q245 12 258 14L503 34Q514 35 515 50L522 351Q522 362 512 367L397 414Z" fill="url(#shade)"/>
        <path d="M117 56L236 15Q245 12 258 14L503 34Q510 35 512 39L395 84Z" fill="url(#light)"/>
        <path d="M264 34l28-9 123 11-27 10Z" fill={ink} strokeWidth="2"/>
        <path d="M275 35l17-5 95 9" fill="none" stroke={paper} strokeWidth="2"/>
        <path d="M395 78L428 65L435 391L391 415Z" fill="url(#medium)"/>
        <path d="M434 65l7 321" strokeWidth="2"/>
        <path d="M442 68l66-25M450 375l65-31" stroke={paper} strokeWidth="2" />
        <g transform="matrix(1 -.427 .02 1 449 92)" strokeWidth="4.8">
          {Array.from({length: 9}, (_, i) => <path key={i} d={`M${i*7} 0v56m0 140v65`}/>)}
        </g>
        <path d="M442 367l75-36" strokeWidth="6"/>
      </g>

      {/* Front panel */}
      <g transform="matrix(1 .125 0 1 110 51)">
        <rect width="302" height="341" rx="16" fill="url(#medium)" stroke={ink} strokeWidth="4"/>
        <rect x="1" y="1" width="295" height="333" rx="14" fill={paper} stroke={ink} strokeWidth="2"/>
        <path fill="url(#light)" d="M6 10H286V324H8Z"/>
        <path d="M18 323H282Q288 323 288 316V19M8 63V14Q8 8 15 8H278" fill="none" stroke={ink} strokeWidth="1.5"/>
        <rect x="22" y="26" width="252" height="228" rx="17" fill="url(#dark)" stroke={ink} strokeWidth="4"/>
        <path d="M25 246L46 221L251 212L271 37V238Q271 251 258 251H36Q30 251 25 246Z" fill="url(#medium)"/>
        <path d="M27 248l18-23h209l14 20-9 5H35Z" fill="url(#light)"/>
        <rect x="36" y="40" width="224" height="198" rx="25" stroke={ink} strokeWidth="4" />
        <rect x="38" y="42" width="220" height="194" rx="23" fill="url(#stripe)"/>
        <path d="M45 100V70Q45 51 65 50L163 48" fill="none" stroke={paper} strokeWidth="2" strokeDasharray="1 3"/>
        <g transform="translate(-108 -48)"><Babbage /></g>
        <rect x="30" y="275" width="28" height="29" rx="2" fill={paper} stroke={ink} strokeWidth="2"/>
        <path d="M36 283l6 6-6 6m9 0h8" stroke={ink} fill="none" strokeWidth="3"/>
        <path d="M140 281H269V290H140Z" stroke={ink} strokeWidth="2"/>
        <path d="M143 293h124m-12 10h10" stroke={ink} strokeWidth="2"/>
        <path d="M8 317h18m-18-5h10" stroke={ink}/>
      </g>

      <Keyboard />
      <path d="M512 352C606 323 630 400 576 407C523 413 487 395 486 448" stroke={ink} fill="none" strokeWidth="5"/>
      <path d="M413 488L460 444L571 460L595 477L509 506Z" fill="url(#medium)"/>
      <g transform="matrix(1 .14 0 1 423 479)" stroke={ink} strokeWidth="3" strokeLinejoin="round">
        <path d="M0 0L51-47Q56-51 64-50L105-47Q116-46 116-35V-27L70 14H6Q0 13 0 8Z" fill="url(#shade)" />
        <path d="M0 0L51-47Q56-51 64-50L105-47Q119-46 110-37L68 4H5Z" fill={paper} />
        <path d="M40-27L59-45H101L83-26Z" fill="url(#light)"/>
        <path d="M8 5H65V11H8Z" fill="url(#medium)" stroke="none"/>
      </g>
    </svg>
  );
}
