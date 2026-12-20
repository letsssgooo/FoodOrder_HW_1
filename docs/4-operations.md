# ДЗ4. Управление трафиком, доставка и наблюдаемость

## 1. Управление трафиком через Istio

### Таймауты и повторы

Повторы вызовов через mesh выполняются только Istio. HTTP- и gRPC-клиенты выполняют одну попытку.

### Связи вне mesh

- 1-5 - локальные действия пользователя на устройстве.
- 6-10 - таймауты в HTTP-клиентах приложений и на входном шлюзе, одна попытка по BUDGET.
- 36 - прием внешнего колбэка на входном шлюзе, таймаут 900 мс, без повторов со стороны Istio.
- 19, 20, 23, 26, 28, 34, 39, 42 - таймауты SQL-операций и повторы транзакций в клиентах PostgreSQL согласно BUDGET и CONTRACTS.
- 24, 43 - таймауты команд и повторы в клиентах Redis.
- 21, 35, 46 - таймауты и повторы в HTTP-клиентах сервисов профилей, платежей и отслеживания при обращении к внешним системам. Повторы платежных операций используют прежний ключ идемпотентности.
- 47, 48, 51, 52 - таймауты и повторы в HTTP-клиентах приложений при загрузке фотографий и платежной страницы.
- 32, 33, 37, 38, 40, 41, 45 - настройка подтверждений и повторов в клиентах Kafka, публикация через outbox и идемпотентная обработка событий по CONTRACTS.

### MAPPING

Имена ресурсов приведены для Helm-релиза `foodorder`. Связи 6-10 и 36 относятся к маршрутам входного шлюза.

| Связь | Операция и идемпотентность | Бюджет, мс / таймаут попытки, мс / попытки / пауза, мс | Ресурс и маршрут | timeout | retries |
| --- | --- | --- | --- | --- | --- |
| 6a, 7a, 8a, 9a, 10a | Войти в систему (login) - нет | 430 / 410 / 1 / 0 | foodorder-routing<br>api-login | 410ms | attempts: 0 |
| 6b, 7b | Получить заказ (getOrder) - да | 610 / 600 / 1 / 0 | foodorder-routing<br>api-orders | 600ms | attempts: 0 |
| 6c, 7c | Получить сохраненные адреса (listDeliveryAddresses) - да | 760 / 750 / 1 / 0 | foodorder-routing<br>api-addresses-catalog | 750ms | attempts: 0 |
| 6d, 7d | Сохранить адрес доставки (saveDeliveryAddress) - да | 760 / 750 / 1 / 0 | foodorder-routing<br>api-addresses-catalog | 750ms | attempts: 0 |
| 6e, 7e | Выполнить поиск по каталогу (searchCatalog) - да | 760 / 750 / 1 / 0 | foodorder-routing<br>api-addresses-catalog | 750ms | attempts: 0 |
| 6f, 7f | Получить страницу меню (getMenu) - да | 760 / 750 / 1 / 0 | foodorder-routing<br>api-addresses-catalog | 750ms | attempts: 0 |
| 6g, 7g | Получить корзину (getCart) - да | 500 / 490 / 1 / 0 | foodorder-routing<br>api-cart | 490ms | attempts: 0 |
| 6h, 7h | Изменить позицию корзины (updateCartItem) - да | 500 / 490 / 1 / 0 | foodorder-routing<br>api-cart | 490ms | attempts: 0 |
| 6i, 7i | Оформить заказ (createOrder) - да | 785 / 775 / 1 / 0 | foodorder-routing<br>api-checkout | 775ms | attempts: 0 |
| 6j, 7j | Запросить отмену заказа (requestOrderCancellation) - да | 610 / 600 / 1 / 0 | foodorder-routing<br>api-orders | 600ms | attempts: 0 |
| 6k, 7k | Получить данные отслеживания заказа (getOrderTracking) - да | 520 / 515 / 1 / 0 | foodorder-routing<br>api-tracking | 515ms | attempts: 0 |
| 8b, 9b | Изменить позицию каталога (updateCatalogItem) - да | 750 / 730 / 1 / 0 | foodorder-routing<br>api-merchant | 730ms | attempts: 0 |
| 8e, 9e | Получить очередь заказов заведения (listMerchantOrders) - да | 750 / 730 / 1 / 0 | foodorder-routing<br>api-merchant | 730ms | attempts: 0 |
| 8f, 9f | Получить карточку заказа заведения (getMerchantOrder) - да | 750 / 730 / 1 / 0 | foodorder-routing<br>api-merchant | 730ms | attempts: 0 |
| 8g, 9g | Принять заказ (acceptOrder)<br>Отклонить заказ (rejectOrder)<br>Отметить готовность заказа (markOrderReady)<br>Принять решение по отмене (decideCancellation) - да | 750 / 730 / 1 / 0 | foodorder-routing<br>api-merchant | 730ms | attempts: 0 |
| 10b | Получить предложение доставки (getCourierOffer) - да | 590 / 580 / 1 / 0 | foodorder-routing<br>api-courier | 580ms | attempts: 0 |
| 10c | Обновить доступность курьера (setCourierAvailability) - да | 590 / 580 / 1 / 0 | foodorder-routing<br>api-courier | 580ms | attempts: 0 |
| 10e | Принять предложение доставки (acceptDeliveryOffer) - да | 590 / 580 / 1 / 0 | foodorder-routing<br>api-courier | 580ms | attempts: 0 |
| 10f | Отклонить предложение доставки (declineDeliveryOffer) - да | 590 / 580 / 1 / 0 | foodorder-routing<br>api-courier | 580ms | attempts: 0 |
| 10g | Подтвердить получение заказа (confirmPickup) - да | 590 / 580 / 1 / 0 | foodorder-routing<br>api-courier | 580ms | attempts: 0 |
| 10h | Подтвердить вручение заказа (confirmHandover) - да | 590 / 580 / 1 / 0 | foodorder-routing<br>api-courier | 580ms | attempts: 0 |
| 10i | Передать координаты курьера (reportCourierPosition) - да | 590 / 580 / 1 / 0 | foodorder-routing<br>api-courier | 580ms | attempts: 0 |
| 10j | Получить прогноз прибытия для курьера (getCourierDeliveryEta) - да | 590 / 580 / 1 / 0 | foodorder-routing<br>api-courier | 580ms | attempts: 0 |
| 36 | Принять колбэк платежного провайдера (receivePaymentCallback) - да | 950 / 900 / 1 / 0 | foodorder-routing<br>api-payment-callback | 900ms | attempts: 0 |
| 11 | Войти в систему (login) - нет | 260 / 250 / 1 / 0 | foodorder-auth-mesh<br>link-11 | 250ms | attempts: 0 |
| 12a | Получить сохраненные адреса (listDeliveryAddresses) - да | 250 / 240 / 1 / 0 | foodorder-profiles-mesh<br>link-12a | 240ms | attempts: 0 |
| 12b | Сохранить адрес доставки (saveDeliveryAddress) - да | 620 / 600 / 1 / 0 | foodorder-profiles-mesh<br>link-12b | 600ms | attempts: 0 |
| 13a | Выполнить поиск по каталогу (searchCatalog) - да | 610 / 590 / 1 / 0 | foodorder-catalog-mesh<br>link-13a | 590ms | attempts: 0 |
| 13b | Получить страницу меню (getMenu) - да | 610 / 590 / 1 / 0 | foodorder-catalog-mesh<br>link-13b | 590ms | attempts: 0 |
| 13c | Изменить позицию каталога (updateCatalogItem) - да | 420 / 400 / 1 / 0 | foodorder-catalog-mesh<br>link-13c | 400ms | attempts: 0 |
| 14a | Получить корзину (getCart) - да | 235 / 220 / 1 / 0 | foodorder-cart-mesh<br>link-14a | 220ms | attempts: 0 |
| 14b | Изменить позицию корзины (updateCartItem) - да | 410 / 400 / 1 / 0 | foodorder-cart-mesh<br>link-14b | 400ms | attempts: 0 |
| 15a | Оформить заказ (createOrder) - да | 680 / 660 / 1 / 0 | foodorder-orders-mesh<br>link-15a | 660ms | attempts: 0 |
| 15b | Получить заказ (getOrder)<br>Получить карточку заказа заведения (getMerchantOrder) - да | 265 / 255 / 1 / 0 | foodorder-orders-mesh<br>link-15b | 255ms | attempts: 0 |
| 15c | Запросить отмену заказа (requestOrderCancellation) - да | 520 / 500 / 1 / 0 | foodorder-orders-mesh<br>link-15c | 500ms | attempts: 0 |
| 15d | Получить очередь заказов заведения (listMerchantOrders) - да | 510 / 490 / 1 / 0 | foodorder-orders-mesh<br>link-15d | 490ms | attempts: 0 |
| 15e | Принять заказ (acceptOrder)<br>Отклонить заказ (rejectOrder)<br>Отметить готовность заказа (markOrderReady)<br>Принять решение по отмене (decideCancellation) - да | 520 / 500 / 1 / 0 | foodorder-orders-mesh<br>link-15e | 500ms | attempts: 0 |
| 16 | Принять колбэк платежного провайдера (receivePaymentCallback) - да | 560 / 540 / 1 / 0 | foodorder-payments-mesh<br>link-16 | 540ms | attempts: 0 |
| 17a | Получить предложение доставки (getCourierOffer) - да | 350 / 330 / 1 / 0 | foodorder-delivery-mesh<br>link-17a | 330ms | attempts: 0 |
| 17b | Обновить доступность курьера (setCourierAvailability) - да | 380 / 360 / 1 / 0 | foodorder-delivery-mesh<br>link-17b | 360ms | attempts: 0 |
| 17d | Принять предложение доставки (acceptDeliveryOffer) - да | 490 / 475 / 1 / 0 | foodorder-delivery-mesh<br>link-17d | 475ms | attempts: 0 |
| 17e | Отклонить предложение доставки (declineDeliveryOffer) - да | 390 / 375 / 1 / 0 | foodorder-delivery-mesh<br>link-17e | 375ms | attempts: 0 |
| 17f | Подтвердить получение заказа (confirmPickup) - да | 420 / 400 / 1 / 0 | foodorder-delivery-mesh<br>link-17f | 400ms | attempts: 0 |
| 17g | Подтвердить вручение заказа (confirmHandover) - да | 420 / 400 / 1 / 0 | foodorder-delivery-mesh<br>link-17g | 400ms | attempts: 0 |
| 18a | Передать координаты курьера (reportCourierPosition) - да | 390 / 375 / 1 / 0 | foodorder-tracking-mesh<br>link-18a | 375ms | attempts: 0 |
| 18b | Получить прогноз прибытия для курьера (getCourierDeliveryEta) - да | 280 / 265 / 1 / 0 | foodorder-tracking-mesh<br>link-18b | 265ms | attempts: 0 |
| 18c | Получить данные отслеживания заказа (getOrderTracking) - да | 445 / 430 / 1 / 0 | foodorder-tracking-mesh<br>link-18c | 430ms | attempts: 0 |
| 22 | Получить адрес доставки (getDeliveryAddress) - да | 190 / 180 / 1 / 0 | foodorder-profiles-mesh<br>link-22 | 180ms | attempts: 0 |
| 27 | Получить цены и наличие позиций (getItemQuotes) - да | 150 / 145 / 1 / 0 | foodorder-catalog-mesh<br>link-27 | 145ms | attempts: 0 |
| 29 | Получить корзину (getCheckoutCart) - да | 150 / 140 / 1 / 0 | foodorder-cart-mesh<br>link-29 | 140ms | attempts: 0 |
| 30 | Получить адрес доставки (getDeliveryAddress) - да | 180 / 170 / 1 / 0 | foodorder-profiles-mesh<br>link-30 | 170ms | attempts: 0 |
| 31 | Проверить условия оформления (validateCheckout) - да | 200 / 190 / 1 / 0 | foodorder-catalog-mesh<br>link-31 | 190ms | attempts: 0 |
| 44 | Получить статус заказа и проверить доступ (Orders.GetOrderTrackingState) - да | 220 / 100 / 2 / 10 | foodorder-orders-mesh<br>link-44 | 210ms | attempts: 1<br>perTryTimeout: 100ms<br>retryOn: unavailable,deadline-exceeded<br>backoff: 10ms |

### Балансировка каталога

Пиковый поток от API-шлюза по связи 13 равен 837,50 RPS. При двух оставшихся репликах шлюза, таймауте 590 мс и запасе 30% лимит активных запросов на один прокси равен 837,50 / 2 * 0,590 * 1,3 = 321,18. Выбираем 350. В dev оценка производительности каталога равна 596 * 0,1 / 0,75 = 79,47 RPS. Лимит 79,47 * 0,590 * 1,3 = 60,95. Выбираем 65. В prod ограничиваем долю исключаемых реплик 40%, чтобы из пяти реплик оставались три для расчетного пика. В dev допускаем временное исключение единственной реплики.

### POOL

Сервис каталога, `DestinationRule` foodorder-catalog-policy.

| Поле | Значение | Влияние на запросы при нагрузке или отказе |
| --- | --- | --- |
| trafficPolicy.loadBalancer.simple | LEAST_REQUEST | Выбирает реплику с меньшим числом активных запросов, снижая перегрузку отдельных реплик. |
| trafficPolicy.connectionPool.http.http2MaxRequests | Dev: 65, prod: 350 | Ограничивает число активных запросов к каталогу на один вызывающий прокси. Запросы сверх лимита отклоняются. |
| trafficPolicy.outlierDetection | consecutive5xxErrors: 5<br>baseEjectionTime: 30s<br>maxEjectionPercent: dev 100, prod 40 | После 5 ошибок 5xx подряд исключает сбойную реплику из балансировки. Начальный срок исключения - 30 с. Доля исключаемых реплик ограничена в каждом окружении. |

## 2. Доставка через Argo CD

### Синхронизация

Для dev включены автоматическая синхронизация, `prune` и `selfHeal`, чтобы быстро доставлять изменения из Git, удалять устаревшие ресурсы и исправлять отклонения конфигурации. В prod синхронизация, удаление ресурсов и исправление отклонений выполняются вручную после проверки изменений.

### HPA

В prod Argo CD игнорирует `/spec/replicas` у API-шлюза при сравнении и синхронизации, чтобы числом реплик управлял HPA.

### Мониторинг

Для `dev` и `prod` настроены отдельные приложения Argo CD `foodorder-monitoring-dev` и `foodorder-monitoring-prod`. Они применяют манифесты из `monitoring/` автоматически в `dev` и вручную в `prod`. Настройки сбора метрик находятся в `monitoring/scrape/`, правила Prometheus - в `monitoring/rules/`. Ресурсы мониторинга размещаются в пространстве имен `monitoring`, а ресурс `Telemetry` входного шлюза Istio - в `istio-ingress`.

## 3. Сбор метрик

Prometheus выбирает `PodMonitor` с меткой `release=monitoring`. Каждый `PodMonitor` находит поды по меткам в указанном пространстве имен.

Prometheus обращается к подам по HTTP. Для приложений `PeerAuthentication` разрешает HTTP без mTLS только на порту метрик `9102`. Прикладные порты наследуют `STRICT`. Метрики Envoy доступны напрямую на штатном порту `15090` прокси и входного шлюза.

Интервал сбора - `15s`. Короткое окно `rate()` в алертах - `5m`, или 300 / 15 = 20 измерений.

### SCRAPE

| Источник | Вид и имя | Селектор | Порт | Путь | Интервал |
| --- | --- | --- | --- | --- | --- |
| Envoy входного шлюза Istio | `PodMonitor` `foodorder-istio-ingress` | `istio-ingress`, `app=istio-ingressgateway` | `http-envoy-prom` (`15090`) | `/stats/prometheus` | `15s` |
| `api-gateway`, `auth`, `profiles`, `catalog`, `cart`, `orders`, `payments`, `delivery`, `tracking`, `customer-web`, `merchant-web`. Метрики обработчиков очередей входят в метрики `orders`, `payments`, `delivery` и `tracking`. | `PodMonitor` `foodorder-applications` | `foodorder`, `app.kubernetes.io/instance=foodorder` | `metrics` (`9102`) | `/metrics` | `15s` |
| Прокси Envoy при каждом из перечисленных приложений | `PodMonitor` `foodorder-istio-sidecars` | `foodorder`, `app.kubernetes.io/instance=foodorder`, `sidecar.istio.io/inject=true` | `http-envoy-prom` (`15090`) | `/stats/prometheus` | `15s` |


## 4. Показатели доступности и задержки

Сценарий S5 - получение статуса заказа, времени прибытия и последних координат курьера. Цели и бюджеты взяты из [таблицы SLO ДЗ2](2-architecture.md#таблица-slo).

Вместо клиентских метрик ДЗ2 используем `istio_requests_total` и `istio_request_duration_milliseconds_bucket` входного шлюза Istio. Доступность оцениваем по ответам, видимым шлюзу, а задержку - от приема запроса шлюзом до ответа.

Telemetry присваивает метку scenario="S5" запросам GET /v1/orders/{orderId}/tracking по шаблону пути маршрута api-tracking. Для остальных запросов значение other. В обоих SLI используем фильтр namespace="istio-ingress", scenario="S5" в числителе и знаменателе.

SLI доступности рассчитывается за завершенный календарный месяц по UTC как доля запросов, завершившихся ошибкой или таймаутом.

Для задержки во входном шлюзе добавлен бакет `600` мс. Долю запросов в пределах порога считаем за 30 суток по приросту бакетов `600` и `+Inf`.

**Хранение в prod.** Срок хранения - 35 суток. Он покрывает окно задержки в 30 суток и календарный месяц до 31 суток.

При максимальной нагрузке оценочное количество активных рядов составляет 150 000 (43 * 500 + 46 * 2 500 + 13 500). При интервале сбора 15 с, сроке хранения 35 суток и оценке 2 байта на измерение объем равен `150 000 * 35 * 86 400 / 15 * 2 = 60 480 000 000` байт, или около 56,3 ГиБ.

С запасом 30% требуется 73,2 ГиБ. При принятых допущениях 100 ГиБ достаточно.

### SLI

| НФТ из ДЗ1 | SLO и окно | Бюджет ошибок | Ряд и файл правил | Бакет | Алерт | Окна и порог алерта | severity |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Доступность операции S5 в каждом регионе | >= 99,99% штатных ответов за календарный месяц (UTC) | 0,01%, или 100 ошибок на 1 млн запросов. За месяц в регионе - `N * 0,0001` с округлением вниз для `N` запросов. При 1 080 000 000 запросов - 108 000 ошибок. | `foodorder:s5_availability_bad_ratio:calendar_month` ([s5-sli.yaml](../monitoring/rules/s5-sli.yaml)) | - | `FoodOrderS5AvailabilityFastBurn` | `1h` и `5m`, расход > 14,4 раза выше допустимого в обоих окнах | `page` |
| Задержка получения статуса заказа, ETA и последних координат (S5) | p99 <= 600 мс за 30 суток | 1%, или 10 800 000 медленных ответов из 1 080 000 000 запросов | `foodorder:s5_latency_good_ratio:30d` ([s5-sli.yaml](../monitoring/rules/s5-sli.yaml)) | `le="600"` | `FoodOrderS5LatencyFastBurn` | `1h` и `5m`, расход > 14,4 раза выше допустимого в обоих окнах | `page` |

## 5. Оповещения о расходовании бюджета ошибок

Для обоих алертов S5 выбраны окна `1h` и `5m` с порогом расходования бюджета `14,4` раза. При равномерном трафике час с таким темпом расходует около 2% бюджета 30-суточного окна (`14,4 / (30 * 24) = 0,02`).

- **Доступность.** Доля ошибок выше `0,0001 * 14,4 = 0,00144` (0,144%).
- **Задержка.** Доля ответов дольше 600 мс выше `0,01 * 14,4 = 0,144` (14,4%).

В `dev` и `prod` Prometheus Operator выбирает ресурсы `PrometheusRule` в пространстве имен `monitoring` по метке `release=monitoring` и загружает правила расчета и оповещений в Prometheus.

## 6. Локальная проверка

Из корня репозитория запустить `python3 scripts/check-dz4.py`.

Версии инструментов - Python 3.12, PyYAML 6.0.1, Terraform 1.14.9, Helm 3.19.0, kubeconform 0.7.0 и promtool 2.45.3. Также нужен `curl`.

Схемы Kubernetes 1.34.0 - из `yannh/kubernetes-json-schema` и OpenAPI Kubernetes `v1.34.0`. Схемы CRD - из чартов Istio 1.32.1, kube-prometheus-stack 96.2.1 и репозитория Argo CD (`v3.2.0`).

Команды выполняются в следующем порядке.

- terraform init -backend=false и terraform validate для infra/platform/, вычисление значений Istio с локальным state.

- helm lint и helm template для всех релизов в dev и prod.

- kubeconform -strict для отрендеренных Helm-манифестов и ресурсов deploy/argocd/ и monitoring/.

- promtool check rules для всех правил с извлечением spec из ресурсов PrometheusRule.
