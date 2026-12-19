import React from 'react';
type Recipient={number:number;name:string;age:number|null;gender:string|null;family?:string};
export function RecipientCards({results,budget}:{results:Recipient[];budget:string}){
  const cad=/^CAD\s*\$\s*(\d+(?:\.\d{1,2})?)$/i.exec(budget.trim());
  const total=cad?new Intl.NumberFormat('en-CA',{style:'currency',currency:'CAD',currencyDisplay:'code'}).format(Number(cad[1])*results.length):null;
  return <div className="recipient-cards">{results.map(r=><article className="recipient-card" key={r.number}>
    <div className="recipient-heading"><span aria-hidden="true">🎁</span><div><small>GIFT #{r.number}</small><h3>{r.name}</h3></div></div>
    <dl><dt>Age</dt><dd>{r.age==null?'Not provided':`${r.age} ${r.age===1?'year':'years'} old`}</dd><dt>Gender</dt><dd>{r.gender?.trim()||'Not provided'}</dd><dt>Family</dt><dd>{r.family?.trim()||'Not available'}</dd><dt>Gift budget</dt><dd>{budget}</dd></dl>
  </article>)}<div className="recipient-total">{results.length} {results.length===1?'gift':'gifts'} · {total?`Total budget: ${total}`:`${budget} per gift`}</div></div>;
}
