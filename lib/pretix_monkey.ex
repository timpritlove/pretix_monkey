defmodule PretixMonkey do
  @moduledoc """
  A client for the Pretix REST API that fetches all invoices (or paid orders) and exports them to CSV.

  Usage:
    pretix_monkey [options]

  Options:
    -o, --output            Output file path (defaults to stdout)
    -O, --organizer         Pretix organizer slug (or PRETIX_ORGANIZER env var)
    -E, --event            Pretix event slug (or PRETIX_EVENT env var)
    -T, --token            Pretix API token (or PRETIX_TOKEN env var)
    -1, --ks1              Kostenstelle1 (optional)
    -2, --ks2              Kostenstelle2 (optional)
    -B, --belegnr          BelegNr prefix (defaults to "Pretix")
    -V, --verrechnungskonto Account number (defaults to "9000")
    -K, --kontenrahmen     Chart of accounts, "skr03" or "skr04" (defaults to "skr04")
    -S, --source           "invoices", "orders" or "auto" (defaults to "auto": invoices,
                           or paid orders if the event has no invoices)
    -C, --storno-steuer    Tax rate (e.g. "7") for cancellation fees that have no tax in
                           Pretix; only applies when exporting orders (default: keep as is)

  Environment:
    PRETIX_ORGANIZER      Alternative to --organizer
    PRETIX_EVENT         Alternative to --event
    PRETIX_TOKEN         Alternative to --token
  """

  @api_url "https://pretix.eu/api/v1"

  @default_kostenstelle1 ""
  @default_kostenstelle2 ""
  @default_belegnr "Pretix"

  @konto_haben %{
    "skr03" => %{"19" => "8400", "7" => "8300"},
    "skr04" => %{"19" => "4400", "7" => "4300"}
  }
  @default_kontenrahmen "skr04"
  @default_verrechnungskonto "9000"

  def get_all_invoices(api_base_url, token) do
    fetch_all("#{api_base_url}/invoices/", token, "invoices")
  end

  def get_all_items(api_base_url, token) do
    fetch_all("#{api_base_url}/items/", token, "items")
  end

  def get_all_orders(api_base_url, token) do
    fetch_all("#{api_base_url}/orders/", token, "orders")
  end

  # Follows the API's pagination ("next") and returns all results of a list endpoint.
  defp fetch_all(url, token, label, accumulated \\ []) do
    headers = [{"Authorization", "Token #{token}"}]

    case Req.get(url, headers: headers) do
      {:ok, response} when response.status == 200 ->
        body = response.body
        accumulated = accumulated ++ body["results"]

        if next_page = body["next"] do
          fetch_all(next_page, token, label, accumulated)
        else
          accumulated
        end

      {:ok, response} ->
        IO.puts(:stderr, "Failed to fetch #{label}: HTTP #{response.status}")
        accumulated

      {:error, reason} ->
        IO.puts(:stderr, "HTTP error: #{Exception.message(reason)}")
        accumulated
    end
  end

  # Picks the German text of a localized Pretix string (e.g. %{"de-informal" => "Standard"}).
  defp localized(nil), do: nil
  defp localized(text) when is_binary(text), do: text

  defp localized(text) when is_map(text) do
    text["de-informal"] || text["de"] || text |> Map.values() |> List.first()
  end

  defp format_amount(amount) when is_binary(amount) do
    {float_amount, _} = Float.parse(amount)
    format_amount(float_amount)
  end

  defp format_amount(amount) when is_float(amount) do
    amount
    |> Float.to_string()
    |> String.replace(".", ",")
  end

  defp get_konto_haben(tax_rate, kontenrahmen) do
    case tax_key(tax_rate) do
      nil -> ""
      key -> @konto_haben[String.downcase(kontenrahmen)][key]
    end
  end

  defp get_steuersatz(tax_rate) do
    case tax_key(tax_rate) do
      nil -> ""
      key -> "USt#{key}"
    end
  end

  # Pretix sends tax rates as decimal strings ("19.00"; since 2026.7 possibly with
  # more decimal places), so compare numerically instead of matching the string.
  defp tax_key(tax_rate) when is_binary(tax_rate) do
    case Float.parse(tax_rate) do
      {rate, _} when rate == 19.0 -> "19"
      {rate, _} when rate == 7.0 -> "7"
      _ -> nil
    end
  end

  defp tax_key(_), do: nil

  defp convert_invoice_to_csv_lines(
         invoice,
         items_map,
         kostenstelle1,
         kostenstelle2,
         belegnr,
         verrechnungskonto,
         kontenrahmen
       ) do
    # Get the invoice number from the invoice data
    invoice_number = "#{belegnr}-#{invoice["number"]}"

    invoice["lines"]
    |> Enum.map(fn line ->
      date = invoice["date"] |> Date.from_iso8601!() |> Calendar.strftime("%d.%m.%Y")

      description =
        case line["item"] do
          nil ->
            line["description"]

          item_id ->
            item = Map.get(items_map, item_id)

            (item && localized(item["name"])) || line["description"]
        end

      [
        date,
        invoice_number,
        "",
        format_amount(line["gross_value"]),
        "EUR",
        description,
        verrechnungskonto,
        get_konto_haben(line["tax_rate"], kontenrahmen),
        get_steuersatz(line["tax_rate"]),
        kostenstelle1,
        kostenstelle2,
        line["description"]
      ]
    end)
  end

  @fee_types %{
    "payment" => "Zahlungsgebühr",
    "shipping" => "Versandkosten",
    "service" => "Servicegebühr",
    "cancellation" => "Stornogebühr",
    "insurance" => "Versicherung",
    "late" => "Verspätungsgebühr",
    "giftcard" => "Geschenkgutschein"
  }

  # Only paid orders are booked; test mode orders are skipped.
  defp bookable_order?(order), do: order["status"] == "p" and not order["testmode"]

  defp convert_order_to_csv_lines(
         order,
         items_map,
         kostenstelle1,
         kostenstelle2,
         belegnr,
         verrechnungskonto,
         kontenrahmen,
         cancellation_tax_rate
       ) do
    beleg = "#{belegnr}-#{order["code"]}"
    note = "Bestellung #{order["code"]}"

    date = order |> order_payment_date() |> Calendar.strftime("%d.%m.%Y")

    positions =
      order["positions"]
      |> Enum.reject(& &1["canceled"])
      |> Enum.map(fn position ->
        {position["price"], position["tax_rate"], position_text(position, items_map), note}
      end)

    fees =
      order["fees"]
      |> Enum.reject(& &1["canceled"])
      |> Enum.map(fn fee ->
        text =
          fee["description"] |> blank_to_nil() || Map.get(@fee_types, fee["fee_type"], "Gebühr")

        if cancellation_tax_rate && untaxed_cancellation_fee?(fee) do
          IO.puts(
            :stderr,
            "Bestellung #{order["code"]}: Stornogebühr ohne Steuer, " <>
              "gebucht mit #{cancellation_tax_rate} % (--storno-steuer)."
          )

          {fee["value"], cancellation_tax_rate, text, note}
        else
          {fee["value"], fee["tax_rate"], text, note}
        end
      end)

    (positions ++ fees)
    |> Enum.reject(fn {amount, _, _, _} -> elem(Float.parse(amount), 0) == 0.0 end)
    |> Enum.map(fn {amount, tax_rate, text, note} ->
      [
        date,
        beleg,
        "",
        format_amount(amount),
        "EUR",
        text,
        verrechnungskonto,
        get_konto_haben(tax_rate, kontenrahmen),
        get_steuersatz(tax_rate),
        kostenstelle1,
        kostenstelle2,
        note
      ]
    end)
  end

  # The order's own payment_date is documented as "deprecated and inaccurate", so take
  # the date of the last confirmed payment (local date in the event's time zone, as
  # sent by Pretix) and fall back to the order's fields only if there is none.
  defp order_payment_date(order) do
    confirmed_payment_dates =
      for payment <- order["payments"] || [],
          payment["state"] == "confirmed",
          payment["payment_date"],
          do: String.slice(payment["payment_date"], 0, 10)

    (Enum.max(confirmed_payment_dates, fn -> nil end) || order["payment_date"] ||
       String.slice(order["datetime"], 0, 10))
    |> Date.from_iso8601!()
  end

  # Cancellation fees created while the event's "tax on cancellation fees" setting was
  # "none" carry no tax rule. With --storno-steuer the order export books them with the
  # given rate instead.
  defp untaxed_cancellation_fee?(fee) do
    fee["fee_type"] == "cancellation" and is_nil(fee["tax_rule"]) and
      elem(Float.parse(fee["tax_rate"] || "0"), 0) == 0.0
  end

  defp position_text(position, items_map) do
    item = Map.get(items_map, position["item"], %{})
    name = localized(item["name"]) || "Artikel #{position["item"]}"

    variation =
      Enum.find(item["variations"] || [], &(&1["id"] == position["variation"]))

    if variation, do: "#{name} – #{localized(variation["value"])}", else: name
  end

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(text), do: if(String.trim(text) == "", do: nil, else: text)

  defp write_csv(data, output_file) do
    header = [
      "Datum",
      "BelegNr",
      "Referenz",
      "Betrag",
      "Währung",
      "Text",
      "KontoSoll",
      "KontoHaben",
      "Steuersatz",
      "Kostenstelle1",
      "Kostenstelle2",
      "Notiz"
    ]

    csv_data = [header | data]
    csv_string = NimbleCSV.RFC4180.dump_to_iodata(csv_data) |> IO.iodata_to_binary()

    case output_file do
      nil ->
        # Write to stdout
        IO.write(csv_string)

      filename ->
        # Write to file
        File.write!(filename, csv_string)
        IO.puts("CSV export completed: #{filename}")
    end
  end

  def main(args) do
    {opts, _, _} =
      OptionParser.parse(args,
        switches: [
          output: :string,
          organizer: :string,
          event: :string,
          token: :string,
          ks1: :string,
          ks2: :string,
          belegnr: :string,
          verrechnungskonto: :string,
          kontenrahmen: :string,
          source: :string,
          storno_steuer: :string
        ],
        aliases: [
          o: :output,
          O: :organizer,
          E: :event,
          T: :token,
          "1": :ks1,
          "2": :ks2,
          B: :belegnr,
          V: :verrechnungskonto,
          K: :kontenrahmen,
          S: :source,
          C: :storno_steuer
        ]
      )

    # Get values from opts with environment variables and defaults as fallbacks
    organizer = opts[:organizer] || System.get_env("PRETIX_ORGANIZER")
    event = opts[:event] || System.get_env("PRETIX_EVENT")
    token = opts[:token] || System.get_env("PRETIX_TOKEN")
    kostenstelle1 = opts[:ks1] || @default_kostenstelle1
    kostenstelle2 = opts[:ks2] || @default_kostenstelle2
    belegnr = opts[:belegnr] || @default_belegnr
    verrechnungskonto = opts[:verrechnungskonto] || @default_verrechnungskonto

    # Create base URL with parameters
    api_base_url = "#{@api_url}/organizers/#{organizer}/events/#{event}"

    # Fetch items first and create a map for easy lookup
    items_map =
      get_all_items(api_base_url, token)
      |> Enum.map(fn item -> {item["id"], item} end)
      |> Map.new()

    kontenrahmen = opts[:kontenrahmen] || @default_kontenrahmen
    cancellation_tax_rate = opts[:storno_steuer]

    if cancellation_tax_rate && tax_key(cancellation_tax_rate) == nil do
      IO.puts(:stderr, "Error: Storno-Steuer must be 7 or 19")
      System.halt(1)
    end

    # Validate kontenrahmen
    if String.downcase(kontenrahmen) not in ["skr03", "skr04"] do
      IO.puts(:stderr, "Error: Kontenrahmen must be either 'skr03' or 'skr04'")
      System.halt(1)
    end

    source = opts[:source] || "auto"

    if source not in ["auto", "invoices", "orders"] do
      IO.puts(:stderr, "Error: Source must be 'auto', 'invoices' or 'orders'")
      System.halt(1)
    end

    invoices = if source == "orders", do: [], else: get_all_invoices(api_base_url, token)

    use_orders =
      case source do
        "orders" ->
          true

        "invoices" ->
          false

        "auto" when invoices == [] ->
          IO.puts(:stderr, "No invoices found for this event, exporting paid orders instead.")
          true

        "auto" ->
          false
      end

    lines =
      if use_orders do
        get_all_orders(api_base_url, token)
        |> Enum.filter(&bookable_order?/1)
        |> Enum.flat_map(
          &convert_order_to_csv_lines(
            &1,
            items_map,
            kostenstelle1,
            kostenstelle2,
            belegnr,
            verrechnungskonto,
            kontenrahmen,
            cancellation_tax_rate
          )
        )
      else
        Enum.flat_map(
          invoices,
          &convert_invoice_to_csv_lines(
            &1,
            items_map,
            kostenstelle1,
            kostenstelle2,
            belegnr,
            verrechnungskonto,
            kontenrahmen
          )
        )
      end

    lines
    |> write_csv(opts[:output])
  end
end
