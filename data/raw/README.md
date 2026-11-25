# Сырые данные Olist: происхождение и правила обращения

**Источник:** Kaggle, датасет `olistbr/brazilian-ecommerce` («Brazilian E-Commerce
Public Dataset by Olist»). **Версия выгрузки:** 2 (та, что отдаёт `kagglehub` на момент
скачивания). **Дата скачивания:** 2026-11-25. **Объём:** 9 CSV, 121 МБ, 1 550 922 записи.

```bash
./.venv/bin/python -c "import kagglehub; kagglehub.dataset_download('olistbr/brazilian-ecommerce')"
# кладёт в ~/.cache/kagglehub/datasets/olistbr/brazilian-ecommerce/versions/2
# дальше: cp <кэш>/*.csv data/raw/ && (cd data/raw && sha256sum *.csv > ../MANIFEST.sha256)
```

Авторизация Kaggle для этого датасета не требуется (публичный); токен нужен только если
Kaggle однажды закроет публичную отдачу — тогда `~/.kaggle/kaggle.json`.

## Состав и размер

| файл | таблица в raw | записей | примечание |
|---|---|---|---|
| olist_customers_dataset.csv | raw.customers | 99 441 | `customer_id` уникален на заказ, клиент — `customer_unique_id` |
| olist_geolocation_dataset.csv | raw.geolocation | 1 000 163 | 19 015 zip-префиксов, у 94.5% больше одной точки (макс 1 146) |
| olist_order_items_dataset.csv | raw.order_items | 112 650 | позиции, одна строка на позицию заказа |
| olist_order_payments_dataset.csv | raw.order_payments | 103 886 | платежей больше, чем заказов: у части заказа несколько платежей |
| olist_order_reviews_dataset.csv | raw.order_reviews | 99 224 | **не** 104 719: 3 852 комментария содержат CRLF внутри поля |
| olist_orders_dataset.csv | raw.orders | 99 441 | 8 статусов, 160 пустых `order_approved_at` |
| olist_products_dataset.csv | raw.products | 32 951 | 610 товаров без категории; опечатки источника `*_lenght` |
| olist_sellers_dataset.csv | raw.sellers | 3 095 | есть пропуски города/штата |
| product_category_name_translation.csv | raw.category_translation | 71 | BOM в начале файла; покрывает 71 из 73 категорий товаров |

Контрольные суммы каждого файла — в `data/MANIFEST.sha256` (формат совместим с
`sha256sum -c`, сверку делает `./run.sh check`).

## Что здесь специально не сделано

* **Строки не трогались.** `wc -l` по этому датасету врёт: у отзывов 104 719 физических
  строки при 99 224 записи, потому что свободный текст переносится внутри кавычек.
  Настоящее количество записей считает только CSV-парсер.
* **NULL не заменён пустой строкой** и наоборот. Проверено: пустые поля в файлах записаны
  без кавычек, сервер приводит их к NULL; кавычек-пустот `""` в датасете нет.
* **Опечатки источника сохранены** (`product_name_lenght`, `product_description_lenght`):
  переименование на этом слое оторвало бы сверку колонок с файлом. Правильное место — staging.

## Лицензия

Olist публикует датасет с ограничениями по использованию; перед публичным размещением
на этапе 7 проверяем текущую формулировку лицензии на странице датасета и в README
держим обязательную атрибуцию источника. Практическое следствие для проекта уже сейчас:
в публичном демо показываются производные агрегаты, а сырые файлы распространяются
ссылкой на Kaggle, а не из этого репозитория (потому и `data/raw/*.csv` в `.gitignore`).
