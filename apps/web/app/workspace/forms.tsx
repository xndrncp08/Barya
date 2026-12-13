"use client";

import { useLayoutEffect, useRef, useState, type ReactNode } from "react";
import { useForm, useWatch } from "react-hook-form";
import { zodResolver } from "@hookform/resolvers/zod";
import { z } from "zod";
import { ArrowRight, X } from "lucide-react";
import { accountNames, currencies, type Account, type Draft } from "@/lib/model";
import { dayKey } from "@/lib/money";

/** A native modal dialog; on phones it presents as a bottom sheet. Escape and the close button both close it. */
export function Dialog({ title, close, children, className = "" }: { title: string; close: () => void; children: ReactNode; className?: string }) {
  const ref = useRef<HTMLDialogElement>(null);
  useLayoutEffect(() => {
    const dialog = ref.current;
    dialog?.showModal();
    return () => dialog?.close();
  }, []);
  return <dialog ref={ref} className={`dialog ${className}`} aria-labelledby="dialog-title" onCancel={(event) => { event.preventDefault(); close(); }}>
    <header><h2 id="dialog-title">{title}</h2><button aria-label="Close dialog" type="button" className="icon-button" onClick={close}><X size={16} strokeWidth={1.5} aria-hidden="true" /></button></header>
    {children}
  </dialog>;
}

type AddKind = "account" | "income" | "expense" | "transfer";
const addSchema = z.object({
  name: z.string().trim().max(100, "Use 100 characters or fewer."),
  amount: z.string().trim().max(16, "The amount is too large."),
  date: z.iso.date("Choose a valid date."),
  currency: z.enum(currencies),
  accountKind: z.enum(["cash", "chequing", "savings", "credit"]),
  accountId: z.string(),
  counterpartyId: z.string(),
});

export function AddForm({ accounts, initialKind, submit }: { accounts: Account[]; initialKind: AddKind; submit: (draft: Draft) => Promise<void> }) {
  const [kind, setKind] = useState<AddKind>(initialKind);
  const [failure, setFailure] = useState("");
  const { register, handleSubmit, setError, control, formState: { errors, isSubmitting } } = useForm<z.input<typeof addSchema>>({
    resolver: zodResolver(addSchema),
    defaultValues: { name: "", amount: "", date: dayKey(), currency: "CAD", accountKind: "chequing", accountId: accounts[0]?.id ?? "", counterpartyId: "" },
  });
  const isAccount = kind === "account";
  const selectedAccount = useWatch({ control, name: "accountId" });
  const source = accounts.find((account) => account.id === selectedAccount);
  const destinations = accounts.filter((account) => account.id !== source?.id && account.currency === source?.currency);

  return <>
    {!isAccount && <div className="kind-picker" role="group" aria-label="Transaction type">
      {(["expense", "income", "transfer"] as const).map((item) => <button key={item} type="button" onClick={() => setKind(item)} aria-pressed={item === kind}>{item[0].toUpperCase() + item.slice(1)}</button>)}
    </div>}
    <form className="stack-form" noValidate onSubmit={handleSubmit(async (data) => {
      setFailure("");
      if (!data.name) return setError("name", { message: isAccount ? "Enter an account name." : "Enter a description." });
      if ((data.amount || !isAccount) && !/^-?\d+(\.\d{1,2})?$/.test(data.amount)) {
        return setError("amount", { message: "Enter an amount with up to two decimal places." });
      }
      if (!isAccount && (data.amount.startsWith("-") || /^0+(\.0+)?$/.test(data.amount))) {
        return setError("amount", { message: "Enter an amount greater than zero." });
      }
      if (!isAccount && !source) return setError("accountId", { message: "Choose an account." });
      if (kind === "transfer" && !destinations.some((account) => account.id === data.counterpartyId)) {
        return setError("counterpartyId", { message: "Choose another account in the same currency." });
      }
      try {
        await submit(isAccount
          ? { kind, name: data.name, currency: data.currency, accountKind: data.accountKind, ...(data.amount ? { amount: data.amount, date: data.date } : {}) }
          : { kind, description: data.name, date: data.date, amount: data.amount, accountId: data.accountId, ...(kind === "transfer" ? { counterpartyId: data.counterpartyId } : {}) });
      } catch (error) {
        setFailure(error instanceof Error ? error.message : "Barya could not save this change.");
      }
    })}>
      <label>{isAccount ? "Account name" : "Description"}<input {...register("name")} placeholder={isAccount ? "e.g. Everyday Chequing" : "e.g. Groceries"} aria-invalid={!!errors.name} />{errors.name && <small className="field-error">{errors.name.message}</small>}</label>
      {isAccount ? <div className="field-grid">
        <label>Account type<select {...register("accountKind")}>{Object.entries(accountNames).map(([value, label]) => <option key={value} value={value}>{label}</option>)}</select></label>
        <label>Currency<select {...register("currency")}>{currencies.map((currency) => <option key={currency}>{currency}</option>)}</select></label>
      </div> : <label>{kind === "transfer" ? "From account" : "Account"}<select {...register("accountId")} aria-invalid={!!errors.accountId}>
        {accounts.map((account) => <option value={account.id} key={account.id}>{account.name} · {account.currency}</option>)}
      </select>{errors.accountId && <small className="field-error">{errors.accountId.message}</small>}</label>}
      {kind === "transfer" && <label>To account<select {...register("counterpartyId")} aria-invalid={!!errors.counterpartyId}>
        <option value="">Choose account</option>{destinations.map((account) => <option value={account.id} key={account.id}>{account.name}</option>)}
      </select>{errors.counterpartyId && <small className="field-error">{errors.counterpartyId.message}</small>}</label>}
      <div className="field-grid">
        <label>{isAccount ? "Opening balance" : `Amount${source ? ` (${source.currency})` : ""}`}<input {...register("amount")} inputMode="decimal" placeholder="0.00" aria-invalid={!!errors.amount} />{errors.amount && <small className="field-error">{errors.amount.message}</small>}</label>
        <label>{isAccount ? "Opening date" : "Date"}<input {...register("date")} type="date" aria-invalid={!!errors.date} />{errors.date && <small className="field-error">{errors.date.message}</small>}</label>
      </div>
      {isAccount && <p className="form-note">Leave the opening balance blank to start at zero. Enter a negative balance for money you owe.</p>}
      {failure && <p className="field-error" role="alert">{failure}</p>}
      <button type="submit" className="button button-primary" disabled={isSubmitting || (!isAccount && !accounts.length)}>{isAccount ? "Add account" : "Save transaction"} <ArrowRight size={17} /></button>
    </form>
  </>;
}
