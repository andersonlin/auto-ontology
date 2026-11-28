// SPDX-License-Identifier: Apache-2.0

'use client';

import Image from 'next/image';
import { useActionState, useState } from 'react';
import type { Branding } from '@/lib/branding';
import { saveBranding } from './actions';

const field =
	'mt-1 block w-full rounded-md border border-zinc-300 bg-white px-3 py-2 text-sm dark:border-zinc-700 dark:bg-zinc-900';
type Mode = 'default' | 'url' | 'upload';

const AssetField = ({
	asset,
	label,
	branding,
}: {
	asset: 'logo' | 'favicon';
	label: string;
	branding: Branding;
}) => {
	const [mode, setMode] = useState<Mode>(branding[`${asset}Mode`]);
	return (
		<fieldset className="space-y-3 rounded-lg border border-zinc-200 p-4 dark:border-zinc-800">
			<legend className="px-1 text-sm font-medium">{label}</legend>
			<Image
				src={branding[asset]}
				width={40}
				height={40}
				unoptimized
				alt={`Current ${label.toLowerCase()}`}
				className="h-10 w-10 rounded bg-zinc-100 object-contain p-1 dark:bg-zinc-800"
			/>
			<label className="block text-sm">
				Image source
				<select
					className={field}
					name={`${asset}Mode`}
					value={mode}
					onChange={(event) => setMode(event.target.value as Mode)}
				>
					<option value="default">Bundled DeepParser image</option>
					<option value="url">Image URL</option>
					<option value="upload">Upload an image</option>
				</select>
			</label>
			{mode === 'url' && (
				<label className="block text-sm">
					Image URL
					<input
						className={field}
						name={`${asset}Url`}
						type="url"
						defaultValue={branding[`${asset}Url`]}
						required
					/>
				</label>
			)}
			{mode === 'upload' && (
				<label className="block text-sm">
					Image file
					<input
						className={field}
						name={`${asset}File`}
						type="file"
						accept=".png,.jpg,.jpeg,.webp,.svg,.ico"
						required={branding[`${asset}Mode`] !== 'upload'}
					/>
					<span className="mt-1 block text-xs text-body">
						PNG, JPEG, WebP, SVG or ICO, up to 384 KB.
					</span>
				</label>
			)}
		</fieldset>
	);
};

export const BrandingForm = ({ branding }: { branding: Branding }) => {
	const [result, action, pending] = useActionState(saveBranding, {});
	return (
		<form action={action} className="max-w-2xl space-y-5">
			<label className="block text-sm font-medium">
				Application name
				<input
					className={field}
					name="name"
					defaultValue={branding.name}
					maxLength={80}
					required
				/>
			</label>
			<div className="grid gap-4 sm:grid-cols-2">
				<AssetField asset="logo" label="Logo" branding={branding} />
				<AssetField asset="favicon" label="Favicon" branding={branding} />
			</div>
			<div className="grid gap-4 sm:grid-cols-2">
				<label className="block text-sm font-medium">
					Primary color
					<input
						name="primary"
						type="color"
						defaultValue={branding.primary}
						className="mt-1 block h-10 w-full"
					/>
				</label>
				<label className="block text-sm font-medium">
					Secondary color
					<input
						name="secondary"
						type="color"
						defaultValue={branding.secondary}
						className="mt-1 block h-10 w-full"
					/>
				</label>
			</div>
			<div className="flex items-center gap-3">
				<button
					type="submit"
					disabled={pending}
					className="rounded-md bg-brand px-4 py-2 text-sm font-medium text-brand-foreground disabled:opacity-50"
				>
					{pending ? 'Saving…' : 'Save branding'}
				</button>
				{result.error && (
					<p role="alert" className="text-sm text-red-600">
						{result.error}
					</p>
				)}
				{result.saved && (
					<p role="status" className="text-sm text-body">
						Branding saved.
					</p>
				)}
			</div>
		</form>
	);
};
