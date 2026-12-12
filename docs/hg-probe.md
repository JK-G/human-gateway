# hg-probe: sprawdzenie Twojego środowiska Claude

hg-probe to mała wtyczka do aplikacji Claude. Uruchamiasz ją raz, a ona zapisuje raport o tym, co potrafi Twoje środowisko: system, dostępne programy, folder, w którym pracuje Claude, i narzędzia, które widzi. Ten raport wysyłasz osobie, która poprosiła Cię o sprawdzenie. Na jego podstawie zdecyduje, jak dać Ci hg.

Wtyczka niczego nie instaluje i niczego nie zmienia na komputerze. Nie łączy się z internetem i nie używa Twoich połączeń z innymi usługami, takimi jak kalendarz czy komunikator: sprawdza tylko, jakie połączenia Claude widzi. Pisze wyłącznie w folderze, który wskażesz: raport `hg-probe-report.md` i mały plik pomocniczy `.hg-probe-hook`.

Jest też druga, nieobowiązkowa wtyczka, hg-probe-panel. Sprawdza, co potrafi panel obok czatu: czy da się w nim przeciągnąć kartę, zmienić plik przyciskiem i napisać do czatu. Dodajesz ją dopiero po pierwszym raporcie (krok 4). Jest osobno: gdy aplikacja przyjmie hg-probe, a tej jednej nie, będzie wiadomo, że kłopot dotyczy panelu, a nie wtyczek w ogóle. Ona też pisze tylko w Twoim folderze: wyniki w pliku `.hg-probe-panel` i pliki próbne w folderze `hg-probe-panel`.

Kroki od 1 do 3 przeszła dotąd jedna osoba, w zakładce Code na Windowsie. Obie wtyczki dały się dodać, raport zapisał się w folderze, a panel w starszej, prostszej wersji pokazał się obok czatu. Obecnego kroku 4 i drogi przez Cowork nikt jeszcze nie przeszedł. Kroki oznaczone "może wyglądać inaczej" pochodzą z dokumentacji Claude'a i nie zostały potwierdzone. Jeśli coś wygląda inaczej, zrób zrzut ekranu i wyślij go razem z raportem.

## 1. Przygotuj folder

Załóż nowy, pusty folder, na przykład na pulpicie, i nazwij go `hg-probe`. Raport trafi właśnie do niego.

## 2. Dodaj wtyczkę hg-probe

Wybierz drogę dla miejsca, w którym piszesz z Claude'em.

### Zakładka Code w aplikacji Claude

1. Kliknij zakładkę **Code**.
2. W rzędzie pod polem wiadomości wybierz środowisko z grupy **Local**, a potem **Open folder...** i wskaż folder `hg-probe`.
3. Kliknij **+** obok pola wiadomości i wybierz **Add plugins**. (może wyglądać inaczej)
4. Jeśli na liście nie ma zbioru wtyczek **human-gateway**, wpisz w pole wiadomości poniższą linię i naciśnij Enter. Potem wróć do punktu 3. (może wyglądać inaczej)

   ```
   /plugin marketplace add JK-G/human-gateway
   ```

5. Znajdź **hg-probe** i dodaj ją. Jeśli aplikacja zapyta o zakres, wybierz ten, który dotyczy tylko tego folderu. (może wyglądać inaczej)
6. Zamknij całą aplikację i otwórz ją ponownie, potem znowu wskaż folder `hg-probe`. Wtyczka zostawia znacznik przy starcie rozmowy, więc potrzebna jest nowa rozmowa w tym folderze.

### Zakładka Cowork w aplikacji Claude

1. Kliknij **Customize**, potem **Plugins**, potem **Add marketplace**, i podaj `JK-G/human-gateway`. (może wyglądać inaczej)
2. Dodaj z listy wtyczkę **hg-probe**. (może wyglądać inaczej)
3. Utwórz w Cowork projekt z folderu `hg-probe` albo podłącz ten folder do rozmowy. (może wyglądać inaczej)
4. Zacznij nową rozmowę w tym projekcie.

Jeśli aplikacja odmówi dodania wtyczki, przepisz dokładny komunikat albo zrób zrzut ekranu. To też jest wynik, którego potrzebujemy.

## 3. Wpisz jedno zdanie

W nowej rozmowie wpisz:

```
Sprawdź moje środowisko dla hg.
```

Możesz też wpisać `/hg-probe:sprawdz`.

Claude uruchomi kilka poleceń, które tylko odczytują informacje. Jeśli poprosi o zgodę na polecenie, możesz ją dać. Na koniec zada jedno pytanie: gdzie z nim piszesz. Wybierz odpowiedź, która pasuje.

## 4. Nieobowiązkowo: panel obok czatu

Ten krok zrób po kroku 3, gdy pierwszy raport jest już w folderze.

1. Dodaj drugą wtyczkę, **hg-probe-panel**, tak samo jak hg-probe w kroku 2: z tego samego zbioru **human-gateway**, w tym samym folderze. (może wyglądać inaczej)
2. Zacznij nową rozmowę w folderze `hg-probe`. W zakładce Code zamknij aplikację i otwórz ją ponownie, tak jak w kroku 2.
3. Wpisz w czacie:

   ```
   /hg-probe-panel
   ```

   Obok czatu otworzy się panel. Jeśli nic się nie pojawi, przejdź do punktu 5.
4. Przejdź osiem kroków w panelu. Każdy mówi, co kliknąć, i pokazuje wynik. Gdy coś nie reaguje, kliknij **Nie działa**: to też jest wynik, którego potrzebujemy. Potem kliknij **Dalej**.
5. W tej samej rozmowie wpisz jeszcze raz to samo zdanie:

   ```
   Sprawdź moje środowisko dla hg.
   ```

   Claude zapisze raport od nowa i dołączy do niego wyniki z panelu. Jeśli panel nie otworzył się w punkcie 3, może się otworzyć teraz. Wtedy przejdź jego kroki i wpisz to zdanie ostatni raz.

W jednym z kroków wtyczka wysyła do czatu krótką wiadomość, a Claude odpowiada jednym słowem. W innym tworzy na chwilę 50 małych plików, mierzy czas i je usuwa.

Jeśli aplikacja odmówi dodania tej wtyczki, przepisz komunikat albo zrób zrzut ekranu i przejdź do kroku 5. Wystarczy wtedy raport z kroku 3.

## 5. Wyślij raport

Raport pojawi się w czacie i w pliku `hg-probe-report.md` w folderze `hg-probe`. Wyślij ten plik osobie, która poprosiła Cię o sprawdzenie. Claude ma pominąć w raporcie Twoje imię, adres e-mail, nazwę użytkownika i nazwę komputera, i sprawdza to przed zapisem. Mimo to przed wysłaniem otwórz plik w edytorze tekstu (Notatnik, TextEdit) i przeczytaj go.

Napisz jej też w wiadomości:

- czy plik był w folderze, czy tylko w czacie,
- czy wtyczka hg-probe-panel została dodana, a jeśli tak, czy po wpisaniu `/hg-probe-panel` obok czatu otworzył się panel,
- zrzut ekranu, jeśli któryś krok wyglądał inaczej niż tutaj.

## 6. Po wszystkim

Dopóki hg-probe jest włączona, zostawia mały plik w każdym folderze, w którym zaczniesz rozmowę. Druga wtyczka nie robi nic, dopóki jej nie wywołasz. Gdy raport zostanie wysłany, możesz wyłączyć lub usunąć hg-probe i hg-probe-panel tam, gdzie były dodane. Folder `hg-probe` możesz skasować.
